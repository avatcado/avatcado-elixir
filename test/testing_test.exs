defmodule Avatcado.TestingTest do
  use ExUnit.Case, async: true
  alias Avatcado.{EORI, Format, Testing, VAT, Webhook}

  test "local VAT checks account for checksums and country aliases" do
    for value <- [
          "DE000000000",
          "nl-111.111.111-b01",
          "FRAB123456789",
          "ABN 51 824 753 556",
          "CHE-222.222.225 TVA",
          "LI222222225",
          "IE1A12345A",
          "NO974760819MVA"
        ] do
      assert :recognized = Format.vat(value)
    end

    for value <- [
          "DE123",
          "NL111111111",
          "AU51824753555",
          "CHE222222224",
          "NO974760818",
          "GB!",
          nil,
          <<255>>
        ] do
      assert :malformed = Format.vat(value)
    end

    assert :unsupported = Format.vat("ZZ111111111")
  end

  test "local EORI syntax differs from VAT and never calls the API" do
    for value <- ["NL111111111", "GB111111111111", "XIABC", "EL123", "GR123"] do
      assert :recognized = Format.eori(value)
    end

    assert :malformed = Format.eori("GB123")
    assert :malformed = Format.eori(nil)
    assert :unsupported = Format.eori("AU51824753556")
  end

  test "isolated mock covers valid, negative, malformed, unavailable and stale lookups" do
    assert :done =
             Testing.with_mock(fn mock ->
               client =
                 mock
                 |> Testing.vat("DE111111111", :valid)
                 |> Testing.vat("DE000000000", :invalid)
                 |> Testing.vat("DE123", :malformed)
                 |> Testing.eori("NL999999999", :unavailable)
                 |> Testing.eori("NL555555555", :stale)
                 |> Testing.client()

               assert {:ok, %{data: %{valid: true}}} = VAT.validate(client, "DE111111111")
               assert {:ok, %{data: %{valid: false}}} = VAT.validate(client, "DE000000000")
               assert {:error, %{code: "invalid_vat_format"}} = VAT.validate(client, "DE123")
               assert {:error, %{kind: :unavailable}} = EORI.validate(client, "NL999999999")
               assert {:ok, %{meta: %{stale: true}}} = EORI.validate(client, "NL555555555")
               assert Testing.calls(mock) == 5
               :done
             end)
  end

  test "unconsumed and unexpected mock calls fail without disclosing input" do
    assert_raise RuntimeError, "Unmet Avatcado mock expectations", fn ->
      Testing.with_mock(fn mock -> Testing.vat(mock, "private", :invalid) end)
    end

    assert_raise RuntimeError, "Unmet Avatcado mock expectations", fn ->
      Testing.with_mock(fn mock ->
        assert {:error, %{kind: :network}} = VAT.validate(Testing.client(mock), "private")
      end)
    end
  end

  test "custom expectations match decoded request bodies and simulate failures" do
    Testing.with_mock(fn mock ->
      call = [request_body: %{vat_number: "DE111111111", cache: false}]

      client =
        mock
        |> Testing.fail(:post, "/v1/validate/async", call)
        |> Testing.respond(
          :post,
          "/v1/validate/async",
          %{error: %{code: "denied", message: "Denied"}},
          [status: 403] ++ call
        )
        |> Testing.client()

      assert {:error, %{kind: :network}} = VAT.submit(client, "DE111111111", cache: false)
      assert {:error, %{kind: :permission}} = VAT.submit(client, "DE111111111", cache: false)
    end)
  end

  test "overlapping tasks have separate queues and the mock is closed at scope exit" do
    for i <- 1..16 do
      Task.async(fn ->
        Testing.with_mock(fn mock ->
          outcome = if rem(i, 2) == 0, do: :valid, else: :invalid
          sdk = mock |> Testing.vat("DE111111111", outcome) |> Testing.client()

          assert {:ok, %{data: data}} =
                   Task.async(fn -> VAT.validate(sdk, "DE111111111") end) |> Task.await()

          assert data.valid == (outcome == :valid)
          mock
        end)
      end)
    end
    |> Task.await_many()
    |> Enum.each(fn mock -> refute Process.alive?(mock) end)
  end

  test "sign exact bytes with a disposable secret" do
    raw =
      JSON.encode!(%{
        event: "test",
        data: %{message: "ready"},
        created_at: "2026-01-15T12:00:00Z"
      })

    headers = Testing.sign_webhook(raw, "offline", 1_768_478_400)

    assert {:ok, %Avatcado.TestEvent{}} =
             Webhook.verify(raw, headers, "offline", now: 1_768_478_400)
  end
end
