defmodule Avatcado.Testing do
  @moduledoc """
  Per-test, network-free helpers. Each mock is a short-lived linked Agent.
  Different tasks can share a mock explicitly. Each expected exchange is
  consumed once, with FIFO ordering among identical requests.
  """
  alias Avatcado.{Client, HTTPResponse, Request}

  @opaque mock :: pid()
  @type outcome :: :valid | :invalid | :malformed | :unavailable | :stale
  @type method :: :get | :post | :put | :delete

  @doc "Run a test and check for unconsumed responses and unexpected calls on successful return."
  @spec with_mock((mock() -> result)) :: result when result: term()
  def with_mock(fun) do
    {:ok, pid} = Agent.start_link(fn -> %{pending: [], calls: 0, unexpected: 0} end)

    try do
      result = fun.(pid)

      unless Agent.get(pid, &(&1.pending == [] and &1.unexpected == 0)) do
        raise "Unmet Avatcado mock expectations"
      end

      result
    after
      Agent.stop(pid)
    end
  end

  @doc "Build an isolated client. Its only transport consumes local expectations."
  @spec client(mock()) :: Client.t()
  def client(mock),
    do: Avatcado.new!(api_key: "avat_test_sdk_fixture", transport: &exchange(mock, &1))

  @doc "Count completed calls, including any unexpected calls."
  @spec calls(mock()) :: non_neg_integer()
  def calls(mock), do: Agent.get(mock, & &1.calls)

  @doc "Expect a single VAT or GST lookup without additional flags."
  @spec vat(mock(), String.t(), outcome()) :: mock()
  def vat(mock, number, outcome), do: lookup(mock, :vat_number, "/v1/validate", number, outcome)

  @doc "Expect a single EORI lookup without additional flags."
  @spec eori(mock(), String.t(), outcome()) :: mock()
  def eori(mock, number, outcome),
    do: lookup(mock, :eori_number, "/v1/eori/validate", number, outcome)

  @doc "Queue an exact path and response with optional request_body, status and headers."
  @spec respond(mock(), method(), String.t(), term(), keyword()) :: mock()
  def respond(mock, method, path, body, opts \\ []) do
    true = Avatcado.valid_keys?(opts, [:request_body, :status, :headers])

    response = %HTTPResponse{
      status: Keyword.get(opts, :status, 200),
      headers: Keyword.get(opts, :headers, %{}),
      body: if(is_binary(body), do: body, else: JSON.encode!(body))
    }

    enqueue(mock, method, path, opts[:request_body], {:ok, response})
  end

  @doc "Simulate a network failure on an exact path and optional request_body."
  @spec fail(mock(), method(), String.t(), keyword()) :: mock()
  def fail(mock, method, path, opts \\ []) do
    true = Avatcado.valid_keys?(opts, [:request_body])
    enqueue(mock, method, path, opts[:request_body], {:error, :network})
  end

  @doc "Generate current signature headers using a disposable test secret and Unix time in seconds."
  @spec sign_webhook(binary(), String.t(), pos_integer()) :: %{String.t() => String.t()}
  def sign_webhook(body, secret, now \\ System.system_time(:second)) do
    stamp = Integer.to_string(now)
    signature = :crypto.mac(:hmac, :sha256, secret, [stamp, ".", body])

    %{
      "x-avatcado-timestamp" => stamp,
      "x-avatcado-signature" => "sha256=" <> Base.encode16(signature, case: :lower)
    }
  end

  defp enqueue(mock, method, path, body, response) do
    expected =
      case body do
        nil -> nil
        raw when is_binary(raw) -> JSON.decode!(raw)
        value -> value |> JSON.encode!() |> JSON.decode!()
      end

    Agent.update(mock, fn state ->
      %{state | pending: state.pending ++ [{{method, path, expected}, response}]}
    end)

    mock
  end

  defp exchange(mock, %Request{method: method, url: url, body: body}) do
    match =
      {method, String.replace_prefix(url, "https://api.avatcado.com", ""),
       body && JSON.decode!(body)}

    Agent.get_and_update(mock, fn state ->
      state = %{state | calls: state.calls + 1}

      case List.keytake(state.pending, match, 0) do
        {{_, response}, rest} -> {response, %{state | pending: rest}}
        nil -> {{:error, :network}, %{state | unexpected: state.unexpected + 1}}
      end
    end)
  end

  defp lookup(mock, field, path, number, outcome) do
    path = path <> "?" <> URI.encode_query([{field, number}])
    meta = %{request_id: "offline"}

    case outcome do
      kind when kind in [:malformed, :unavailable] ->
        {status, code} =
          case kind do
            :unavailable -> {503, "upstream_unavailable"}
            :malformed when field == :vat_number -> {422, "invalid_vat_format"}
            :malformed -> {422, "invalid_eori_format"}
          end

        error = %{field => number, code: code, message: "Synthetic lookup failure"}
        respond(mock, :get, path, %{error: error, meta: meta}, status: status)

      kind when kind in [:valid, :invalid, :stale] ->
        stale = kind == :stale
        now = "2026-01-15T12:00:00Z"

        data = %{
          field => number,
          valid: kind != :invalid,
          company: nil,
          requested_at: now,
          country_code: String.slice(number, 0, 2) |> String.upcase()
        }

        meta =
          Map.merge(meta, %{
            mode: "test",
            source: "test",
            source_status: if(stale, do: "unavailable", else: "live"),
            stale: stale,
            cached: stale,
            cached_at: if(stale, do: now)
          })

        respond(mock, :get, path, %{data: data, meta: meta})
    end
  end
end
