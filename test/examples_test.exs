Code.require_file("../examples/checkout/checkout.exs", __DIR__)
Code.require_file("../examples/first_request.exs", __DIR__)

defmodule Avatcado.ExamplesTest do
  use ExUnit.Case, async: true
  alias Avatcado.Testing

  test "checkout preserves distinct decisions and defers unresolved lookups" do
    for {outcome, decision} <- [
          valid: :verified,
          invalid: :unregistered,
          malformed: :correct_format,
          stale: :review,
          unavailable: :retry_later
        ] do
      Testing.with_mock(fn mock ->
        client = mock |> Testing.vat("DE111111111", outcome) |> Testing.client()
        assert Checkout.check(client, "DE111111111") == decision
      end)
    end
  end

  test "receiver stores each signed business outcome only once per account" do
    fixture = File.read!("tests/fixtures/contract-v1.json") |> JSON.decode!()
    secret = fixture["webhook_secret"]
    {:ok, store} = Checkout.start_link()

    for %{"body" => raw} <- Enum.flat_map(fixture["cases"], &Map.get(&1, "callbacks", [])) do
      headers = Testing.sign_webhook(raw, secret)
      assert :rejected = Checkout.receive_event(store, :a, raw <> " ", headers, secret)

      if JSON.decode!(raw)["event"] == "test" do
        assert :test = Checkout.receive_event(store, :a, raw, headers, secret)
      else
        assert :recorded = Checkout.receive_event(store, :a, raw, headers, secret)
        assert :duplicate = Checkout.receive_event(store, :a, raw, headers, secret)
        assert :recorded = Checkout.receive_event(store, :b, raw, headers, secret)
      end
    end

    assert Checkout.count(store) == 6
  end

  test "first request requires a test key and handles outages without leaking input" do
    assert :invalid_key = FirstRequest.run("avat_live_example", fn _ -> raise "unexpected" end)
    assert :invalid_key = FirstRequest.run("avat_test_", fn _ -> raise "unexpected" end)

    Testing.with_mock(fn mock ->
      client =
        mock
        |> Testing.vat("DE111111111", :valid)
        |> Testing.vat("DE111111111", :unavailable)
        |> Testing.client()

      assert {:ok, true} = FirstRequest.run(client.api_key, client.transport)
      assert :retry_later = FirstRequest.run(client.api_key, client.transport)
    end)
  end
end
