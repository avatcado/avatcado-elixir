defmodule Avatcado.Gateway do
  @moduledoc false

  alias Avatcado.{EORI, Error, HTTP, Rates, Request, Response, VAT, Webhook, Webhooks}

  @key "avat_test_sdk_fixture"
  @options [:cache, :fallback, :requester_vat_number, :cursor, :limit, :status, :enabled]

  def load!(path) do
    %{"version" => 1, "cases" => cases, "webhook_secret" => secret} =
      File.read!(path) |> JSON.decode!()

    callbacks = Enum.flat_map(cases, &Map.get(&1, "callbacks", []))
    53 = length(cases)
    53 = length(Enum.uniq_by(cases, &Map.fetch!(&1, "id")))
    14 = length(Enum.uniq_by(cases, &Map.fetch!(&1, "operation")))
    5 = length(callbacks)
    %{"cases" => cases, "callbacks" => callbacks, "webhook_secret" => secret}
  end

  def validate_origin!(origin) do
    unless is_binary(origin) and Regex.match?(~r|\Ahttp://127\.0\.0\.1:[1-9][0-9]{0,4}\z|, origin) and
             URI.parse(origin).port <= 65535 do
      raise ArgumentError, "An explicit HTTP loopback port is required"
    end

    :ok
  end

  # This is the only network entry point. The gateway releases its replies
  # together once every operation has arrived.
  def run!(path \\ "contract.json") do
    origin = System.fetch_env!("AVATCADO_BASE_URL")
    :ok = validate_origin!(origin)
    fixture = load!(path)
    {:ok, _} = Application.ensure_all_started(:avatcado)

    client =
      Avatcado.new!(
        api_key: @key,
        base_url: origin,
        timeout: 300_000,
        total_timeout: 300_000,
        retries: 0
      )

    fixture["cases"]
    |> Task.async_stream(
      fn item ->
        try do
          check!(client, item)
        catch
          _, _ -> :failed
        end
      end,
      max_concurrency: 53,
      timeout: 310_000,
      ordered: false
    )
    |> Enum.each(fn {:ok, :ok} -> :ok end)

    request = %Request{
      method: :get,
      url: origin <> "/__sdk/callbacks",
      headers: %{"authorization" => "Bearer " <> @key},
      timeout: 30_000
    }

    {:ok, %{status: 200, body: body}} = HTTP.request(request)
    callbacks = JSON.decode!(body)
    true = callbacks == fixture["callbacks"]
    Enum.each(callbacks, &verify!(&1, fixture["webhook_secret"]))
    IO.puts("Elixir gateway checks passed")
  catch
    _, _ ->
      IO.puts(:stderr, "Elixir gateway checks failed")
      System.halt(1)
  end

  def check!(client, item) do
    expected = item["response"]
    body = expected["body"]
    headers = expected["headers"]

    actual =
      case invoke(client, item) do
        {:ok, %Response{} = response} ->
          compare!(Map.fetch!(body, "data"), response.data)
          compare!(Map.fetch!(body, "meta"), response.meta)
          response

        {:error, %Error{} = error} ->
          compare!(Map.fetch!(body, "error"), error.problem)
          true = error.request_id == body["meta"]["request_id"]
          true = error.validation_id == body["meta"]["validation_id"]
          error
      end

    true = expected["status"] == actual.status
    limit = actual.rate_limit

    for {field, key} <- [
          limit: "x-ratelimit-limit",
          remaining: "x-ratelimit-remaining",
          burst_limit: "x-burst-limit",
          burst_remaining: "x-burst-remaining",
          retry_after: "retry-after"
        ] do
      true = Map.fetch!(limit, field) == (headers[key] && String.to_integer(headers[key]))
    end

    compare!(headers["x-ratelimit-reset"], limit.reset)
    :ok
  end

  def verify!(%{"body" => body, "headers" => headers}, secret) do
    now = String.to_integer(headers["x-avatcado-timestamp"])
    {:ok, event} = Webhook.verify(body, headers, secret, now: now)
    payload = JSON.decode!(body)
    compare!(payload, event)

    key =
      case payload["event"] do
        "test" -> nil
        "batch.completed" -> "batch:" <> payload["data"]["batch_id"]
        _ -> "validation:" <> payload["meta"]["request_id"]
      end

    ^key = Webhook.event_key(event)

    for {raw, at} <- [{body <> " ", now}, {body, now - 301}, {body, now + 301}] do
      {:error, %Error{kind: :invalid_webhook}} = Webhook.verify(raw, headers, secret, now: at)
    end

    :ok
  end

  defp compare!(expected, %DateTime{} = actual) do
    {:ok, at, _} = DateTime.from_iso8601(expected)
    :eq = DateTime.compare(at, actual)
  end

  defp compare!(expected, actual) when is_struct(actual) do
    fields = Map.new(Map.from_struct(actual), fn {k, v} -> {Atom.to_string(k), v} end)
    for {key, value} <- expected, do: compare!(value, Map.fetch!(fields, key))
    for {key, value} <- fields, not Map.has_key?(expected, key), do: nil = value
  end

  defp compare!(expected, actual) when is_list(actual) do
    true = length(expected) == length(actual)
    Enum.zip_with(expected, actual, &compare!/2)
  end

  defp compare!(expected, actual), do: true = expected == actual

  defp invoke(client, item) do
    request = item["request"]
    uri = URI.parse(request["path"])
    params = Map.merge(request["body"] || %{}, URI.decode_query(uri.query || ""))

    options =
      for key <- @options, name = Atom.to_string(key), Map.has_key?(params, name) do
        value =
          case {key, params[name]} do
            {:limit, raw} -> String.to_integer(raw)
            {k, "true"} when k in [:cache, :fallback] -> true
            {k, "false"} when k in [:cache, :fallback] -> false
            {_, raw} -> raw
          end

        {key, value}
      end

    opts = [request_id: request["headers"]["x-request-id"]] ++ options
    parts = String.split(uri.path, "/")

    case item["operation"] do
      "validateVatNumber" -> VAT.validate(client, params["vat_number"], opts)
      "batchValidateVatNumbers" -> VAT.validate_batch(client, params["vat_numbers"], opts)
      "asyncValidateVatNumber" -> VAT.submit(client, params["vat_number"], opts)
      "asyncBatchValidateVatNumbers" -> VAT.submit_batch(client, params["vat_numbers"], opts)
      "validateEoriNumber" -> EORI.validate(client, params["eori_number"], opts)
      "listVatRates" -> Rates.list(client, opts)
      "getVatRateByCountry" -> Rates.get(client, Enum.fetch!(parts, 3), opts)
      "getWebhookConfig" -> Webhooks.get_config(client, opts)
      "putWebhookConfig" -> Webhooks.set_config(client, params["url"], opts)
      "deleteWebhookConfig" -> Webhooks.delete_config(client, opts)
      "testWebhook" -> Webhooks.test(client, opts)
      "listWebhookDeliveries" -> Webhooks.list_deliveries(client, opts)
      "getWebhookDelivery" -> Webhooks.get_delivery(client, Enum.fetch!(parts, 4), opts)
      "replayWebhookDelivery" -> Webhooks.replay_delivery(client, Enum.fetch!(parts, 4), opts)
    end
  end
end
