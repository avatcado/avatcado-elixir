defmodule Avatcado.EvidenceTest do
  use ExUnit.Case, async: true

  alias Avatcado.{Cancellation, EORI, Error, HTTPResponse, Rates, Testing, VAT, Webhook, Webhooks}

  @number "DE000000000"
  @job "00000000-0000-4000-8000-000000000001"
  @now "2026-01-15T12:00:00Z"
  @answer %{
    valid: false,
    vat_number: @number,
    country_code: "DE",
    company: nil,
    requested_at: @now
  }
  @meta %{source: "test", source_status: "live", cached: false, stale: false}
  @trace %{request_id: "trace", request_duration_ms: 2}

  defp response(body, status \\ 200, headers \\ %{}) do
    {:ok, %HTTPResponse{status: status, headers: headers, body: JSON.encode!(body)}}
  end

  defp client(body, status \\ 200, headers \\ %{}) do
    Avatcado.new!(
      api_key: "avat_test_sdk_fixture",
      transport: fn _ -> response(body, status, headers) end
    )
  end

  defp reply(data, meta \\ @trace), do: client(%{data: data, meta: meta})

  defp malformed(result, expected \\ 200) do
    assert {:error, %Error{kind: :invalid_response, status: ^expected, retryable: false}} = result
  end

  test "cache evidence cannot contradict registration" do
    meta = Map.merge(@meta, @trace)

    for change <- [
          %{source: " "},
          %{source_status: ""},
          %{stale: true},
          %{mode: "other"},
          %{cached: true},
          %{source_status: "unavailable"},
          %{cached_at: @now},
          %{source_status: "cached", cached: true, stale: true, cached_at: @now}
        ] do
      malformed(VAT.validate(reply(@answer, Map.merge(meta, change)), @number))
    end

    eori = @answer |> Map.delete(:vat_number) |> Map.put(:eori_number, @number)

    for status <- ["fallback", "degraded"] do
      malformed(EORI.validate(reply(eori, %{meta | source_status: status}), @number))
    end

    sdk = reply(Map.put(@answer, :future, 1), %{meta | source_status: "future"})

    assert {:ok, %{data: %{valid: false}, meta: %{source_status: "future"}}} =
             VAT.validate(sdk, @number)
  end

  test "success envelopes reject conflicting outcomes and aliases" do
    body = %{data: @answer, meta: Map.merge(@meta, @trace)}

    for field <- ["ERROR", "Error", "Data", "META"] do
      malformed(VAT.validate(client(Map.put(body, field, nil)), @number))
    end
  end

  test "direct and queued results account for each supplied entry" do
    batch = %{
      results: [%{data: @answer, meta: @meta}],
      summary: %{total: 1, succeeded: 1, failed: 0}
    }

    malformed(VAT.validate_batch(reply(batch), [@number, @number]))

    accepted = %{batch_id: @job, total: 1, accepted: 1, status: "pending", rejected: []}
    queued = client(%{data: accepted, meta: @trace}, 202)
    malformed(VAT.submit_batch(queued, [@number, @number]), 202)

    for partial <- [
          Map.delete(@meta, :source),
          Map.delete(@meta, :source_status),
          %{@meta | stale: true}
        ] do
      malformed(
        VAT.validate_batch(reply(%{batch | results: [%{data: @answer, meta: partial}]}), [@number])
      )
    end

    failed = %{
      error: %{code: "unavailable", message: "wait", vat_number: "NL111111111B01"},
      meta: %{vat_number: @number}
    }

    other = %{results: [failed], summary: %{total: 1, succeeded: 0, failed: 1}}
    malformed(VAT.validate_batch(reply(other), [@number]))
  end

  test "webhook operations require usable confirmations and cursors" do
    malformed(Webhooks.delete_config(reply(%{deleted: false})))

    for {url, secret} <- [
          {"https://example.test", " "},
          {"http://example.test", "secret"},
          {"https://key@example.test", "secret"}
        ] do
      malformed(
        Webhooks.get_config(
          reply(%{url: url, signing_secret: secret, enabled: true, created_at: @now})
        )
      )
    end

    for status <- [999, 0, 204] do
      malformed(Webhooks.test(reply(%{success: false, status_code: status, duration_ms: 1})))
    end

    entry = %{
      url: "https://example.test",
      id: @job,
      event_type: "test",
      success: true,
      response_status: 200,
      duration_ms: 1,
      attempt_number: 1,
      created_at: @now
    }

    for change <- [
          %{id: "other"},
          %{response_status: 0},
          %{attempt_number: 0},
          %{url: "http://example.test"}
        ] do
      page = reply(%{deliveries: [Map.merge(entry, change)], has_more: true})
      malformed(Webhooks.list_deliveries(page))
    end
  end

  test "unclear retry instructions cannot authorize a second exchange" do
    refusal = %{error: %{code: "burst_limit_exceeded", message: "wait"}, meta: @trace}

    for headers <- [
          %{"Retry-After" => "0", "retry-after" => "3600"},
          %{"retry-after" => ""},
          %{"retry-after" => "0, 1"},
          %{"retry-after" => "+0"},
          %{"retry-after" => "bad"}
        ] do
      assert {:error, %Error{kind: :rate_limited, retryable: false}} =
               VAT.submit(client(refusal, 429, headers), @number)

      assert {:error, %Error{status: 503, retryable: false}} =
               Rates.list(client(%{}, 503, headers))
    end

    for field <- ["Data", "META", "ERROR"] do
      assert {:error, %Error{kind: :rate_limited, retryable: false}} =
               VAT.submit(client(Map.put(refusal, field, nil), 429), @number)
    end

    assert {:error, %Error{retryable: true, rate_limit: %{retry_after: 0}}} =
             VAT.submit(
               client(refusal, 429, %{"Retry-After" => "Sun, 06 Nov 1994 08:49:37 GMT"}),
               @number
             )
  end

  test "cancellation during transport completion wins the race" do
    token = Cancellation.new()

    adapter = fn _ ->
      Cancellation.cancel(token)
      response(%{data: @answer, meta: Map.merge(@meta, @trace)})
    end

    sdk = Avatcado.new!(api_key: "avat_test_sdk_fixture", transport: adapter)

    assert {:error, %Error{kind: :cancelled, retryable: false}} =
             VAT.validate(sdk, @number, cancellation: token)
  end

  test "a stopped caller leaves no active adapter" do
    owner = self()

    adapter = fn _ ->
      send(owner, {:started, self()})
      Process.sleep(2_000)
      {:error, :network}
    end

    sdk = Avatcado.new!(api_key: "avat_test_sdk_fixture", transport: adapter)
    caller = Task.async(fn -> VAT.validate(sdk, @number) end)
    assert_receive {:started, worker}, 1_000
    ref = Process.monitor(worker)
    Task.shutdown(caller, :brutal_kill)
    assert_receive {:DOWN, ^ref, :process, ^worker, _}, 500
  end

  test "signed deliveries require consistent identities and evidence" do
    signed = %{
      created_at: @now,
      event: "validation.completed",
      data: @answer,
      meta: Map.put(@meta, :request_id, @job)
    }

    for message <- [
          %{signed | meta: %{request_id: @job}},
          %{signed | meta: Map.put(signed.meta, :stale, true)},
          Map.put(signed, :error, %{code: "unavailable", message: "wait"}),
          %{created_at: @now, event: "test", data: %{message: " "}},
          %{
            created_at: @now,
            event: "validation.failed",
            data: %{vat_number: @number},
            meta: %{request_id: @job},
            error: %{code: "unavailable", message: "wait", vat_number: "AT000000000"}
          }
        ] do
      body = JSON.encode!(message)
      headers = Testing.sign_webhook(body, "synthetic", 100)

      assert {:error, %Error{kind: :invalid_webhook}} =
               Webhook.verify(body, headers, "synthetic", now: 100)
    end

    batch = %{
      created_at: @now,
      event: "batch.completed",
      data: %{
        batch_id: @job,
        summary: %{total: 1, succeeded: 1, failed: 0},
        results: [%{data: @answer, meta: %{}}]
      }
    }

    body = JSON.encode!(batch)
    headers = Testing.sign_webhook(body, "synthetic", 100)

    assert {:ok, %Avatcado.BatchCompletedEvent{}} =
             Webhook.verify(body, headers, "synthetic", now: 100)
  end

  test "retry budget includes observer time" do
    owner = self()

    adapter = fn _ ->
      send(owner, :sent)
      response(%{}, 503, %{"retry-after" => "1"})
    end

    observer = fn _ -> Process.sleep(170) end

    sdk =
      Avatcado.new!(
        api_key: "avat_test_sdk_fixture",
        transport: adapter,
        retries: 1,
        total_timeout: 1_100,
        on_attempt: observer
      )

    assert {:error, %Error{status: 503}} = Rates.list(sdk)
    assert_received :sent
    refute_received :sent
  end
end
