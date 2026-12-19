defmodule Avatcado.ClientTest do
  use ExUnit.Case, async: true
  alias Avatcado.{Cancellation, EORI, Error, HTTPResponse, Rates, Response, VAT, Webhooks}

  @key "avat_test_sdk_fixture"
  @uuid "00000000-0000-4000-8000-000000000001"
  @positive %{
    data: %{
      valid: true,
      vat_number: "DE111111111",
      country_code: "DE",
      company: nil,
      requested_at: "2026-01-15T12:00:00Z"
    },
    meta: %{
      request_id: "private",
      source: "test",
      source_status: "live",
      mode: "test",
      cached: false,
      stale: false
    }
  }
  @burst %{
    error: %{code: "burst_limit_exceeded", message: "refused"},
    meta: %{request_id: "private"}
  }

  defp client(adapter, options \\ []) do
    Avatcado.new!([api_key: @key, transport: adapter] ++ options)
  end

  defp reply(status \\ 200, body \\ @positive, headers \\ %{}) do
    raw = if is_binary(body), do: body, else: JSON.encode!(body)
    {:ok, %HTTPResponse{status: status, headers: headers, body: raw}}
  end

  test "typed response and exact URL with distinct booleans" do
    owner = self()

    sdk =
      client(fn req ->
        send(owner, {:request, req})

        reply(200, @positive, %{
          "X-RateLimit-Limit" => "500",
          "X-RateLimit-Remaining" => "499",
          "X-RateLimit-Reset" => "2026-02-01T00:00:00Z",
          "X-Burst-Limit" => "10",
          "X-Burst-Remaining" => "9"
        })
      end)

    assert {:ok,
            %Response{
              data: %Avatcado.VATResult{valid: true, company: nil, consultation_number: nil}
            } = result} =
             VAT.validate(sdk, "A &+/",
               requester_vat_number: "NL111111111B01",
               cache: false,
               fallback: true,
               request_id: "private"
             )

    assert_receive {:request, req}
    assert req.method == :get

    assert req.url ==
             "https://api.avatcado.com/v1/validate?vat_number=A+%26%2B%2F&requester_vat_number=NL111111111B01&cache=false&fallback=true"

    assert req.headers["authorization"] == "Bearer " <> @key
    assert req.headers["x-request-id"] == "private"
    assert is_nil(req.body)
    assert result.data.requested_at == ~U[2026-01-15 12:00:00Z]
    assert result.rate_limit.limit == 500
    assert result.rate_limit.remaining == 499
    assert result.rate_limit.reset == ~U[2026-02-01 00:00:00Z]
    assert result.rate_limit.burst_limit == 10
    assert result.rate_limit.burst_remaining == 9

    for value <- [sdk, req, result, result.data, result.meta] do
      refute inspect(value) =~ ~r/private|DE111|NL111|avat_test/
    end
  end

  test "bad credentials and unknown options fail before dispatch" do
    for key <- ["", " ", "test\r\nAuthorization: bad", nil] do
      assert {:error, %Error{kind: :configuration}} = Avatcado.new(api_key: key)
    end

    for option <- [
          timeout: 0,
          total_timeout: -1,
          max_retry_delay: 0,
          retries: 11,
          base_url: "https://example.test",
          base_url: "http://127.0.0.1:8080@other",
          base_url: "http://127.0.0.1:65536",
          transport: false,
          on_attempt: 2,
          unsupported: true
        ] do
      assert {:error, %Error{kind: :configuration}} = Avatcado.new([{:api_key, @key}, option])
    end

    assert_raise ArgumentError, fn -> Avatcado.new!(api_key: "") end
  end

  test "input validation prevents unwanted calls" do
    owner = self()

    sdk =
      client(fn _ ->
        send(owner, :sent)
        reply()
      end)

    for result <- [
          VAT.validate(sdk, ""),
          VAT.validate(sdk, "DE", cache: "false"),
          VAT.validate_batch(sdk, List.duplicate("DE", 51)),
          VAT.submit_batch(sdk, []),
          VAT.submit_batch(sdk, List.duplicate("DE", 1001)),
          EORI.validate(sdk, "  "),
          Rates.get(sdk, "../"),
          Rates.list(sdk, request_id: "\r\n"),
          Webhooks.get_delivery(sdk, "../"),
          Webhooks.set_config(sdk, "http://example.test"),
          Webhooks.list_deliveries(sdk, limit: 0),
          Webhooks.list_deliveries(sdk, cursor: "bad"),
          Webhooks.list_deliveries(sdk, status: :invalid)
        ] do
      assert {:error, %Error{kind: :invalid_argument}} = result
    end

    refute_received :sent
  end

  test "malformed replies never become a completed negative" do
    raw = JSON.encode!(@positive)

    for body <- [
          "{}",
          "null",
          "<html>",
          raw <> "{}",
          String.replace(raw, ~s("valid":true), ~s("valid":null)),
          String.replace(raw, ~s("valid":true), ~s("valid":false,"valid":true)),
          String.replace(raw, "2026-01-15", "invalid"),
          JSON.encode!(put_in(@positive.data.valid, "false"))
        ] do
      sdk = client(fn _ -> reply(200, body) end)
      assert {:error, %Error{kind: :invalid_response}} = VAT.validate(sdk, "DE111111111")
    end

    sdk = client(fn _ -> reply(200, Map.put(@positive, :future, 42)) end)
    assert {:ok, %Response{data: %{valid: true}}} = VAT.validate(sdk, "DE111111111")
  end

  test "read retries use one private correlation ID and bounded traces" do
    owner = self()
    {:ok, count} = Agent.start_link(fn -> 0 end)

    sdk =
      client(
        fn _ ->
          case Agent.get_and_update(count, fn i -> {i, i + 1} end) do
            0 -> reply(503, "not json", %{"retry-after" => "0"})
            _ -> reply()
          end
        end,
        retries: 1,
        on_attempt: &send(owner, {:attempt, &1})
      )

    assert {:ok, _} = VAT.validate(sdk, "DE111111111")
    assert_receive {:attempt, %{will_retry: true, path: "/v1/validate", request_id: id}}
    assert_receive {:attempt, %{will_retry: false, request_id: ^id}}
    assert Agent.get(count, & &1) == 2
    Agent.stop(count)
  end

  test "cancellation stops in-flight work and waiting retries" do
    owner = self()

    for stage <- [:active, :backoff] do
      token = Cancellation.new()

      sdk =
        client(
          fn _ ->
            if stage == :active do
              send(owner, :ready)
              Process.sleep(2_000)
            end

            reply(503, "outage", %{"retry-after" => "1"})
          end,
          retries: 1,
          on_attempt: fn _ -> if stage == :backoff, do: send(owner, :ready) end
        )

      task = Task.async(fn -> Rates.list(sdk, cancellation: token) end)
      assert_receive :ready, 500
      Cancellation.cancel(token)
      assert {:error, %Error{kind: :cancelled}} = Task.await(task, 500)
      assert {:error, %Error{kind: :cancelled}} = Rates.list(sdk, cancellation: token)
      refute_received :ready
    end
  end

  test "attempt and combined timeout bound an uncooperative transport" do
    for options <- [[timeout: 25], [total_timeout: 25]] do
      sdk =
        client(
          fn _ ->
            Process.sleep(2_000)
            reply()
          end,
          options
        )

      assert {:error, %Error{kind: :timeout}} = Rates.list(sdk)
    end
  end

  test "ambiguous writes never retry" do
    owner = self()

    for failure <- [
          {:error, :network},
          reply(307, ""),
          reply(503, "outage"),
          reply(429, %{error: %{code: "burst_limit_exceeded"}}),
          reply(429, Map.put(@burst, :data, nil)),
          reply(429, @burst, %{"retry-after" => "999999999"})
        ] do
      sdk =
        client(
          fn _ ->
            send(owner, :sent)
            failure
          end,
          retries: 2
        )

      for write <- [
            fn -> VAT.submit(sdk, "DE111111111") end,
            fn -> VAT.submit_batch(sdk, ["DE111111111"]) end,
            fn -> VAT.validate_batch(sdk, ["DE111111111"]) end,
            fn -> Webhooks.set_config(sdk, "https://example.test") end,
            fn -> Webhooks.delete_config(sdk) end,
            fn -> Webhooks.test(sdk) end,
            fn -> Webhooks.replay_delivery(sdk, @uuid) end
          ] do
        assert {:error, %Error{}} = write.()
        assert_received :sent
        refute_received :sent
      end
    end
  end

  test "structured burst refusals can retry a write" do
    owner = self()
    {:ok, count} = Agent.start_link(fn -> 0 end)

    sdk =
      client(
        fn req ->
          send(owner, {:sent, req.body, req.headers})

          case Agent.get_and_update(count, fn i -> {i, i + 1} end) do
            0 ->
              reply(429, @burst, %{"retry-after" => "0"})

            _ ->
              reply(202, %{
                data: %{request_id: @uuid, vat_number: "DE111111111", status: "pending"},
                meta: %{request_id: "private"}
              })
          end
        end,
        retries: 1
      )

    assert {:ok, %Response{data: %{request_id: @uuid}}} = VAT.submit(sdk, "DE111111111")
    assert_received {:sent, body, headers}
    assert_received {:sent, ^body, ^headers}
    Agent.stop(count)
  end

  test "errors and telemetry keep private fields out of logs" do
    owner = self()

    sdk =
      client(
        fn _ ->
          reply(403, %{
            error: %{
              code: "private_identifier",
              message: "DE111111111",
              docs_url: "https://other.invalid",
              upgrade_url: "https://other.invalid"
            },
            meta: %{request_id: "private"}
          })
        end,
        on_attempt: &send(owner, {:attempt, &1})
      )

    assert {:error, %Error{kind: :permission, request_id: "private", status: 403} = error} =
             Webhooks.get_delivery(sdk, @uuid)

    assert is_nil(error.problem.docs_url)
    assert is_nil(error.problem.upgrade_url)
    assert_received {:attempt, attempt}

    refute inspect([error, error.problem, attempt, attempt.path, attempt.code]) =~
             ~r/private|DE111|00000000/

    other = client(fn _ -> raise "private" end)
    assert {:error, %Error{kind: :network}} = Rates.list(other)
  end

  test "concurrent calls share no credentials or mutable state" do
    owner = self()

    sdk =
      client(fn req ->
        send(owner, {:id, req.headers["x-request-id"]})
        reply()
      end)

    values =
      Task.async_stream(1..48, fn _ -> VAT.validate(sdk, "DE111111111") end, max_concurrency: 16)

    assert Enum.all?(values, &match?({:ok, {:ok, %Response{data: %{valid: true}}}}, &1))

    ids =
      for _ <- 1..48 do
        assert_received {:id, id}
        id
      end

    assert length(Enum.uniq(ids)) == 48
  end
end
