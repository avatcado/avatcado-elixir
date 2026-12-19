Code.require_file("../scripts/gateway.exs", __DIR__)

defmodule Avatcado.ContractTest do
  use ExUnit.Case, async: true

  alias Avatcado.{Gateway, HTTPResponse}

  @fixture Gateway.load!("tests/fixtures/contract-v1.json")
  for item <- @fixture["cases"] do
    test "contract #{item["id"]}", do: check_exchange(unquote(Macro.escape(item)))
  end

  defp check_exchange(item) do
    owner = self()
    expected = item["request"]
    response = item["response"]

    transport = fn request ->
      send(owner, {:request, request})

      {:ok,
       %HTTPResponse{
         status: response["status"],
         headers: response["headers"],
         body: JSON.encode!(response["body"])
       }}
    end

    client = Avatcado.new!(api_key: "avat_test_sdk_fixture", transport: transport)
    assert :ok = Gateway.check!(client, item)
    assert_received {:request, request}
    refute_received {:request, _}
    assert request.url == "https://api.avatcado.com" <> expected["path"]
    assert request.method |> Atom.to_string() |> String.upcase() == expected["method"]
    assert request.headers["authorization"] == "Bearer avat_test_sdk_fixture"
    assert request.headers["accept"] == "application/json"
    assert request.headers["user-agent"] == "avatcado-elixir/" <> Avatcado.version()
    assert Map.drop(request.headers, ~w(authorization accept user-agent)) == expected["headers"]
    assert (request.body && JSON.decode!(request.body)) == expected["body"]
  end

  for item <- @fixture["callbacks"] do
    @callback_item item
    test "callback #{item["headers"]["x-avatcado-delivery-id"]}" do
      assert :ok = Gateway.verify!(@callback_item, @fixture["webhook_secret"])
    end
  end

  test "only literal loopback origins with an explicit port are accepted for gateway tests" do
    assert :ok = Gateway.validate_origin!("http://127.0.0.1:8080")

    for value <- [
          nil,
          "",
          "https://api.avatcado.com",
          "http://localhost:80",
          "http://127.0.0.1",
          "http://127.0.0.1:0",
          "http://127.0.0.1:65536",
          "http://127.0.0.1:81/",
          "http://127.0.0.1:80@other",
          "http://127.0.0.1:80\n"
        ] do
      assert_raise ArgumentError, fn -> Gateway.validate_origin!(value) end
    end
  end
end
