defmodule Avatcado.Decoder do
  @moduledoc false

  alias Avatcado.{Error, HTTPResponse, Problem, RateLimit, Response}

  @max_bytes 16 * 1024 * 1024
  @uuid ~r/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
  @errors %{
    400 => :invalid_request,
    401 => :authentication,
    403 => :permission,
    404 => :not_found,
    422 => :invalid_request,
    429 => :rate_limited,
    502 => :unavailable,
    503 => :unavailable,
    504 => :unavailable
  }

  def uuid?(value), do: is_binary(value) and Regex.match?(@uuid, value)

  # Reject duplicate fields before converting into maps. Only static model
  # keys are converted to atoms, even when a server sends additional fields.
  def parse(raw) when is_binary(raw) and byte_size(raw) <= @max_bytes do
    case JSON.decode(raw, nil,
           object_start: fn _ -> %{} end,
           object_push: fn key, value, acc ->
             if Map.has_key?(acc, key), do: throw(:invalid)
             Map.put(acc, key, value)
           end,
           object_finish: fn fields, old -> {fields, old} end
         ) do
      {fields, nil, rest} when is_map(fields) ->
        if String.trim(rest) != "", do: throw(:invalid)
        fields

      _ ->
        throw(:invalid)
    end
  end

  def parse(_), do: throw(:invalid)

  def decode(response, data, meta, expected, id, read, opts \\ [])

  def decode(
        %HTTPResponse{status: status, headers: headers, body: body},
        data_type,
        meta_type,
        expected,
        id,
        read,
        opts
      )
      when status in 100..599 and is_map(headers) and is_binary(body) do
    fields = normalize_headers(headers)
    rate = rate_limit(fields)
    submitted = opts[:submitted]

    valid_delay =
      not Map.has_key?(fields, "retry-after") or
        (opts[:native] != true and is_integer(rate.retry_after))

    cond do
      status == expected ->
        try do
          root = parse(body)
          envelope!(root, "error")
          data = convert(data_type, root["data"])
          meta = convert(meta_type, root["meta"])
          if is_list(data) and length(data) != meta.count, do: throw(:invalid)
          if submitted && total(data) != submitted, do: throw(:invalid)
          {:ok, %Response{status: status, data: data, meta: meta, rate_limit: rate}}
        catch
          _, _ ->
            {:error,
             %Error{kind: :invalid_response, status: status, rate_limit: rate, request_id: id}}
        end

      status in 200..299 ->
        {:error,
         %Error{kind: :invalid_response, status: status, request_id: id, rate_limit: rate}}

      true ->
        {:error, failure(body, status, rate, id, read, valid_delay)}
    end
  catch
    _, _ -> {:error, %Error{kind: :invalid_response, status: status, request_id: id}}
  end

  def decode(_, _, _, _, id, _, _), do: {:error, %Error{kind: :invalid_response, request_id: id}}

  defp total(%Avatcado.BatchResult{summary: summary}), do: summary.total
  defp total(%Avatcado.BatchSubmission{total: count}), do: count

  defp envelope!(root, conflicting) do
    for name <- Map.keys(root) do
      field = String.downcase(name, :ascii)

      if field == conflicting or (field in ["meta", "data", "error"] and field != name),
        do: throw(:invalid)
    end
  end

  def record(model, raw) when is_map(raw) do
    fields =
      Map.new(model.__fields__(), fn {name, type} ->
        key = Atom.to_string(name)
        if not match?({:optional, _}, type) and not Map.has_key?(raw, key), do: throw(:invalid)
        {name, convert(type, raw[key])}
      end)

    model |> struct!(fields) |> validate()
  end

  def record(_, _), do: throw(:invalid)

  defp convert({kind, _}, nil) when kind in [:optional, :nullable], do: nil
  defp convert({kind, type}, value) when kind in [:optional, :nullable], do: convert(type, value)

  defp convert({:array, type}, values) when is_list(values),
    do: Enum.map(values, &convert(type, &1))

  defp convert(:text, value) when is_binary(value), do: value
  defp convert(:boolean, value) when is_boolean(value), do: value
  defp convert(:count, value) when is_integer(value) and value >= 0, do: value
  defp convert(:amount, value) when is_number(value), do: value

  defp convert(:time, value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, at, _} -> at
      _ -> throw(:invalid)
    end
  end

  defp convert(:json, value) when is_map(value), do: value

  defp convert(:headers, value) when is_map(value) do
    if Enum.all?(value, fn {_, v} -> is_binary(v) end), do: value, else: throw(:invalid)
  end

  defp convert(model, value) when is_atom(model) and is_map(value), do: record(model, value)
  defp convert(_, _), do: throw(:invalid)

  defp validate(
         %Avatcado.BatchItem{data: nil, error: %Avatcado.ValidationError{} = error, meta: meta} =
           item
       ) do
    number = meta.vat_number || error.vat_number
    matching_number!(number, error)
    %{item | error: %{error | vat_number: number}}
  end

  defp validate(%Avatcado.BatchItem{data: %Avatcado.VATResult{}, error: nil} = item), do: item
  defp validate(%Avatcado.BatchItem{}), do: throw(:invalid)

  defp validate(%kind{results: results, summary: summary} = data)
       when kind in [Avatcado.BatchResult, Avatcado.BatchCompletion] do
    failed = Enum.count(results, &(!is_nil(&1.error)))

    if results == [] or length(results) != summary.total or summary.failed != failed or
         summary.succeeded != summary.total - failed,
       do: throw(:invalid)

    historical = kind == Avatcado.BatchCompletion
    if historical and not uuid?(data.batch_id), do: throw(:invalid)

    for item <- results, item.data != nil do
      provenance!(item.meta, if(historical, do: :historical, else: :vat))
    end

    data
  end

  defp validate(%Avatcado.BatchSubmission{} = batch) do
    if batch.total == 0 or batch.total != batch.accepted + length(batch.rejected),
      do: throw(:invalid)

    case batch do
      %{accepted: 0, batch_id: nil, status: "completed"} ->
        batch

      %{accepted: n, status: "pending", batch_id: id} when n > 0 ->
        if uuid?(id), do: batch, else: throw(:invalid)

      _ ->
        throw(:invalid)
    end
  end

  defp validate(%Avatcado.Submission{} = job) do
    if job.status == "pending" and uuid?(job.request_id) and present?(job.vat_number),
      do: job,
      else: throw(:invalid)
  end

  defp validate(%Avatcado.Rejection{} = row) do
    matching_number!(row.vat_number, row.error)
    row
  end

  defp validate(%Avatcado.ValidationFailedEvent{} = event) do
    matching_number!(event.data.vat_number, event.error)
    event
  end

  defp validate(%Avatcado.ValidationCompletedEvent{} = event) do
    provenance!(event.meta, :vat)
    event
  end

  defp validate(%Avatcado.WebhookMeta{} = meta) do
    if uuid?(meta.request_id), do: meta, else: throw(:invalid)
  end

  defp validate(%Avatcado.TestMessage{} = data) do
    if present?(data.message), do: data, else: throw(:invalid)
  end

  defp validate(%kind{} = meta)
       when kind in [Avatcado.VATMeta, Avatcado.EORIMeta, Avatcado.BatchMeta] do
    if not present?(meta.request_id) or meta.mode not in [nil, "test"], do: throw(:invalid)

    case kind do
      Avatcado.VATMeta -> provenance!(meta, :vat)
      Avatcado.EORIMeta -> provenance!(meta, :eori)
      Avatcado.BatchMeta -> :ok
    end

    meta
  end

  defp validate(%Avatcado.VATResult{} = data) do
    if present?(data.vat_number) and country?(data.country_code), do: data, else: throw(:invalid)
  end

  defp validate(%Avatcado.EORIResult{} = data) do
    if present?(data.eori_number) and country?(data.country_code), do: data, else: throw(:invalid)
  end

  defp validate(%Avatcado.VATRate{} = data) do
    if country?(data.country_code) and present?(data.country_name) and
         Regex.match?(~r/\A[A-Za-z]{3}\z/, data.currency), do: data, else: throw(:invalid)
  end

  defp validate(%Avatcado.WebhookConfig{} = config) do
    if endpoint?(config.url) and present?(config.signing_secret),
      do: config,
      else: throw(:invalid)
  end

  defp validate(%Avatcado.Deletion{deleted: false}), do: throw(:invalid)
  defp validate(%Avatcado.DeliveryPage{has_more: true, deliveries: []}), do: throw(:invalid)

  defp validate(%Avatcado.DeliveryOutcome{} = outcome) do
    if consistent?(outcome.status_code, outcome.success), do: outcome, else: throw(:invalid)
  end

  defp validate(%kind{} = row) when kind in [Avatcado.Delivery, Avatcado.DeliveryDetail] do
    if uuid?(row.id) and row.attempt_number > 0 and present?(row.event_type) and
         endpoint?(row.url) and consistent?(row.response_status, row.success),
       do: row,
       else: throw(:invalid)
  end

  defp validate(%{request_id: id} = value) do
    if present?(id), do: value, else: throw(:invalid)
  end

  defp validate(%Avatcado.ValidationError{} = error) do
    if present?(error.code) and present?(error.message), do: error, else: throw(:invalid)
  end

  defp validate(%Avatcado.FailedValidation{} = data) do
    if present?(data.vat_number), do: data, else: throw(:invalid)
  end

  defp validate(value), do: value

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
  defp country?(code), do: Regex.match?(~r/\A[A-Za-z]{2}\z/, code)

  defp matching_number!(number, error) do
    if not present?(number) or error.vat_number not in [nil, number], do: throw(:invalid)
  end

  defp provenance!(meta, registry) do
    missing =
      is_nil(meta.source) or is_nil(meta.source_status) or is_nil(meta.cached) or
        is_nil(meta.stale)

    cond do
      registry == :historical and missing ->
        # Earlier signed batches can omit registry fields.
        if meta.cached == false and (meta.stale == true or meta.cached_at != nil),
          do: throw(:invalid)

      missing or not present?(meta.source) or not present?(meta.source_status) ->
        throw(:invalid)

      meta.cached != (meta.cached_at != nil) or (meta.stale and not meta.cached) ->
        throw(:invalid)

      meta.source_status == "live" and meta.cached ->
        throw(:invalid)

      meta.source_status == "cached" and (not meta.cached or meta.stale) ->
        throw(:invalid)

      meta.source_status == "unavailable" and not meta.cached ->
        throw(:invalid)

      meta.source_status == "degraded" and (registry == :eori or not meta.cached) ->
        throw(:invalid)

      meta.source_status == "fallback" and (registry == :eori or meta.cached) ->
        throw(:invalid)

      true ->
        :ok
    end
  end

  defp endpoint?(url) do
    match?(
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}}
      when host not in [nil, ""],
      URI.new(url)
    )
  end

  defp consistent?(nil, success), do: not success
  defp consistent?(status, success), do: status in 100..599 and success == status in 200..299

  defp failure(raw, status, rate, id, read, valid_delay) do
    {problem, request_id, validation_id, burst} = problem(raw, status, id)

    %Error{
      kind: Map.get(@errors, status, :api),
      status: status,
      code: problem.code,
      request_id: request_id,
      validation_id: validation_id,
      problem: problem,
      rate_limit: rate,
      retryable: valid_delay and (burst or (read and status in [502, 503, 504]))
    }
  end

  defp problem(raw, status, id) do
    body = parse(raw)
    envelope!(body, "data")
    problem = record(Problem, body["error"])

    unless Regex.match?(~r/\A(?!(?:avat|vtly|whsec)_)[a-z][a-z0-9_]{0,79}\z/, problem.code),
      do: throw(:invalid)

    docs =
      if problem.docs_url == "https://docs.avatcado.com/errors/" <> problem.code,
        do: problem.docs_url

    upgrade =
      if problem.upgrade_url in [
           "https://www.avatcado.com/dashboard/billing",
           "https://avatcado.com/dashboard/billing"
         ],
         do: problem.upgrade_url

    received = get_in(body, ["meta", "request_id"])
    valid_id = is_binary(received) and String.trim(received) != ""
    validation = get_in(body, ["meta", "validation_id"])

    burst =
      status == 429 and problem.code == "burst_limit_exceeded" and is_binary(problem.message) and
        String.trim(problem.message) != "" and valid_id

    {%{problem | docs_url: docs, upgrade_url: upgrade}, if(valid_id, do: received, else: id),
     if(is_binary(validation), do: validation), burst}
  catch
    _, _ -> {%Problem{code: "invalid_response"}, id, nil, false}
  end

  defp number(value) when is_binary(value) and byte_size(value) <= 32 do
    if Regex.match?(~r/\A[0-9]+\z/, value), do: String.to_integer(value)
  end

  defp number(_), do: nil

  defp retry_after(value) when not is_binary(value) or byte_size(value) > 128, do: nil

  defp retry_after(value) do
    cond do
      Regex.match?(~r/\A[0-9]{33,}\z/, value) ->
        4_294_967_295

      seconds = number(value) ->
        seconds

      true ->
        case :httpd_util.convert_request_date(String.to_charlist(value)) do
          {{_, _, _}, {_, _, _}} = date ->
            if Calendar.strftime(NaiveDateTime.from_erl!(date), "%a, %d %b %Y %H:%M:%S GMT") !=
                 value,
               do: throw(:invalid)

            max(
              :calendar.datetime_to_gregorian_seconds(date) -
                :calendar.datetime_to_gregorian_seconds(:calendar.universal_time()),
              0
            )

          _ ->
            nil
        end
    end
  catch
    _, _ -> nil
  end

  # A repeated delay header cannot safely be reduced to the shorter value.
  def normalize_headers(headers) do
    Enum.reduce(headers, %{}, fn {key, value}, acc ->
      name = String.downcase(to_string(key), :ascii)
      Map.update(acc, name, to_string(value), fn _ -> "" end)
    end)
  end

  defp rate_limit(fields) do
    reset =
      case DateTime.from_iso8601(fields["x-ratelimit-reset"] || "") do
        {:ok, at, _} -> at
        _ -> nil
      end

    %RateLimit{
      limit: number(fields["x-ratelimit-limit"]),
      remaining: number(fields["x-ratelimit-remaining"]),
      reset: reset,
      burst_limit: number(fields["x-burst-limit"]),
      burst_remaining: number(fields["x-burst-remaining"]),
      retry_after: retry_after(fields["retry-after"])
    }
  end
end
