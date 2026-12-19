defmodule Avatcado.WebhookTest do
  use ExUnit.Case, async: true
  alias Avatcado.{Error, Webhook}

  @raw ~s({"event":"test", "data":{"message":"café"}, "created_at":"2026-01-15T12:00:00Z"}\n)
  @stamp 1_768_478_400
  @secret "synthetic-webhook-key-v1"

  defp headers(family, body \\ @raw) do
    signature = :crypto.mac(:hmac, :sha256, @secret, ["#{@stamp}.", body])

    [
      {"X-#{family}-Timestamp", "#{@stamp}"},
      {"X-#{family}-Signature", "sha256=" <> Base.encode16(signature, case: :lower)}
    ]
  end

  test "accepts matching current, historical, and combined headers at window boundaries" do
    a = headers("Avatcado")
    b = headers("Vatly")

    for h <- [a, b, a ++ b, Map.new(a), Map.new(a, fn {k, v} -> {k, [v]} end)],
        delta <- [-300, 0, 300] do
      assert {:ok, %Avatcado.TestEvent{data: %{message: "café"}} = event} =
               Webhook.verify(@raw, h, @secret, now: @stamp + delta)

      assert is_nil(Webhook.event_key(event))
      refute inspect(event) =~ "café"
    end
  end

  test "rejects duplicates, mismatches and partial pairs before trusting the payload" do
    a = headers("Avatcado")
    b = headers("Vatly")

    for h <- [
          [],
          a ++ a,
          [hd(a), List.last(b)],
          a ++ [hd(b)],
          a ++ [{"x-avatcado-timestamp", "#{@stamp}"}],
          a ++ [{"x-avatcado-event", "validation.completed"}],
          a ++ [{"x-avatcado-delivery-id", "a"}, {"x-vatly-delivery-id", "b"}],
          a ++ [{"x-avatcado-event", ["test", "test"]}],
          a ++ [{"x-avatcado-event", "test,test"}],
          a ++ headers("Vatly", @raw <> " "),
          [{"x-avatcado-timestamp", "0#{@stamp}"}, List.last(a)],
          [hd(a), {"x-avatcado-signature", "sha256=0"}],
          nil
        ] do
      assert {:error, %Error{kind: :invalid_webhook}} =
               Webhook.verify(@raw, h, @secret, now: @stamp)
    end
  end

  test "rejects changed bytes, stale or future timestamps, invalid options and incorrect keys" do
    for {body, key, opts} <- [
          {String.trim(@raw), @secret, [now: @stamp]},
          {@raw, "wrong", [now: @stamp]},
          {@raw, "", [now: @stamp]},
          {@raw, @secret, [now: @stamp - 301]},
          {@raw, @secret, [now: @stamp + 301]},
          {@raw, @secret, [now: @stamp + 1, tolerance: 0]},
          {@raw, @secret, [now: @stamp, tolerance: 301]},
          {@raw, @secret, [now: @stamp, uncertain: true]},
          {@raw, @secret, [now: @stamp, now: @stamp]}
        ] do
      assert {:error, %Error{kind: :invalid_webhook}} =
               Webhook.verify(body, headers("Avatcado"), key, opts)
    end
  end

  test "rejects a correctly signed but unrecognizable or ambiguous event" do
    for payload <- [
          "",
          "[]",
          "{}",
          String.replace(@raw, "test", "unknown"),
          @raw <> "{}",
          String.replace(@raw, "\"test\"", "\"other\",\"event\":\"test\""),
          String.replace(@raw, "\"message\"", "\"other\"")
        ] do
      assert {:error, %Error{kind: :invalid_webhook}} =
               Webhook.verify(payload, headers("Avatcado", payload), @secret, now: @stamp)
    end
  end
end
