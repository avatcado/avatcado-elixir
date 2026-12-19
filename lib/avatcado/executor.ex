defmodule Avatcado.Executor do
  @moduledoc false
  alias Avatcado.{Attempt, Cancellation, Client, Decoder, Error, Request, Transport}

  @public_codes ~w(invalid_vat_format invalid_eori_format unauthorized forbidden not_found
    tier_insufficient webhook_not_configured upstream_unavailable upstream_member_state_unavailable
    burst_limit_exceeded rate_limit_exceeded network timeout cancelled invalid_response)

  def invalid, do: {:error, %Error{kind: :invalid_argument}}
  def text?(s), do: is_binary(s) and String.valid?(s) and String.trim(s) != ""
  def flag?(b), do: b in [nil, true, false]

  def valid?(opts, allowed \\ []) do
    Avatcado.valid_keys?(opts, [:request_id, :cancellation | allowed]) and
      (is_nil(opts[:request_id]) or
         (is_binary(opts[:request_id]) and
            Regex.match?(~r/\A[A-Za-z0-9._:-]{1,128}\z/, opts[:request_id]))) and
      (is_nil(opts[:cancellation]) or is_struct(opts[:cancellation], Cancellation))
  end

  def call(%Client{} = client, method, path, opts, data, meta, fields \\ [], extra \\ []) do
    if valid?(opts, Keyword.keys(fields)) do
      params = Enum.reject(fields, fn {_, value} -> is_nil(value) end)
      deadline = clock() + client.total_timeout
      id = opts[:request_id] || Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
      url = client.base_url <> path

      headers = %{
        "authorization" => "Bearer " <> client.api_key,
        "accept" => "application/json",
        "user-agent" => "avatcado-elixir/" <> Avatcado.version(),
        "x-request-id" => id
      }

      {url, headers, body} =
        cond do
          params == [] ->
            {url, headers, nil}

          method == :get ->
            {url <> "?" <> URI.encode_query(params), headers, nil}

          true ->
            {url, Map.put(headers, "content-type", "application/json"),
             JSON.encode!(Map.new(params))}
        end

      request = %Request{
        method: method,
        url: url,
        headers: headers,
        body: body,
        timeout: client.timeout,
        cancellation: opts[:cancellation]
      }

      op = %{
        data: data,
        meta: meta,
        expected: extra[:expected] || 200,
        submitted: if(fields[:vat_numbers], do: length(fields[:vat_numbers])),
        template: extra[:template] || path,
        id: id
      }

      attempt(client, request, op, deadline, 1)
    else
      invalid()
    end
  end

  defp clock, do: System.monotonic_time(:millisecond)

  defp attempt(client, request, op, deadline, n) do
    started = clock()
    remaining = deadline - started

    cond do
      Cancellation.cancelled?(request.cancellation) ->
        {:error, %Error{kind: :cancelled, request_id: op.id}}

      remaining <= 0 ->
        {:error, %Error{kind: :timeout, request_id: op.id}}

      true ->
        budget = min(remaining, client.timeout)
        reply = exchange(client.transport, %{request | timeout: budget}, op)

        result =
          cond do
            Cancellation.cancelled?(request.cancellation) ->
              {:error, %Error{kind: :cancelled, code: "cancelled", request_id: op.id}}

            clock() >= started + budget ->
              {:error,
               %Error{
                 kind: :timeout,
                 code: "timeout",
                 request_id: op.id,
                 retryable: request.method == :get
               }}

            true ->
              reply
          end

        wait = delay(result, client, n, deadline)

        observe(
          client.on_attempt,
          request.method,
          op,
          n,
          result,
          clock() - started,
          not is_nil(wait)
        )

        if is_nil(wait) or wait >= deadline - clock() do
          result
        else
          pause(request.cancellation, clock() + wait)
          attempt(client, request, op, deadline, n + 1)
        end
    end
  end

  defp exchange(transport, request, op) do
    read = request.method == :get

    case Transport.exchange(transport, request) do
      {:ok, reply} ->
        Decoder.decode(reply, op.data, op.meta, op.expected, op.id, read,
          submitted: op.submitted,
          native: transport == Avatcado.HTTP
        )

      {:error, kind} ->
        {:error,
         %Error{
           kind: kind,
           code: Atom.to_string(kind),
           request_id: op.id,
           retryable: read and kind in [:network, :timeout]
         }}
    end
  end

  defp delay({:error, %Error{retryable: true} = error}, client, n, deadline)
       when n <= client.retries do
    timeout =
      case error.rate_limit do
        %{retry_after: seconds} when is_integer(seconds) ->
          seconds * 1000

        _ ->
          base = 100 * Integer.pow(2, n - 1)
          base + :rand.uniform(base) - 1
      end

    if timeout <= client.max_retry_delay and timeout < deadline - clock(), do: timeout
  end

  defp delay(_, _, _, _), do: nil

  defp pause(cancellation, until_at) do
    remaining = until_at - clock()

    if remaining > 0 and not Cancellation.cancelled?(cancellation) do
      Process.sleep(if cancellation, do: min(10, remaining), else: remaining)
      pause(cancellation, until_at)
    end
  end

  defp observe(nil, _, _, _, _, _, _), do: :ok

  defp observe(observer, method, op, n, {_, value}, elapsed, will_retry) do
    code =
      case value do
        %Error{code: code} when code in @public_codes -> code
        %Error{kind: kind} -> Atom.to_string(kind)
        _ -> nil
      end

    observer.(%Attempt{
      method: String.upcase(Atom.to_string(method)),
      path: op.template,
      request_id: op.id,
      number: n,
      status: value.status,
      elapsed: elapsed,
      code: code,
      will_retry: will_retry
    })
  catch
    # Instrumentation must not disguise an accepted write as a failure.
    _, _ -> :ok
  end
end
