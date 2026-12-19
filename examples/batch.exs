alias Avatcado.{Testing, VAT}

fixture = File.read!(Path.expand("../tests/fixtures/contract-v1.json", __DIR__)) |> JSON.decode!()
batch = Enum.find(fixture["cases"], &(&1["id"] == "batch-mixed"))

Testing.with_mock(fn mock ->
  request = batch["request"]["body"]

  client =
    mock
    |> Testing.respond(:post, "/v1/validate/batch", batch["response"]["body"],
      request_body: request
    )
    |> Testing.client()

  {:ok, %{data: batch}} = VAT.validate_batch(client, request["vat_numbers"])

  for item <- batch.results do
    case item do
      %{data: %{valid: true}} -> IO.puts("registered")
      %{data: %{valid: false}} -> IO.puts("unregistered")
      %{error: %{code: "upstream_unavailable"}} -> IO.puts("defer")
      _ -> IO.puts("review")
    end
  end
end)
