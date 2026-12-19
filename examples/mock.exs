alias Avatcado.{Testing, VAT}

Testing.with_mock(fn mock ->
  client = mock |> Testing.vat("DE000000000", :invalid) |> Testing.client()
  {:ok, %{data: %{valid: false}}} = VAT.validate(client, "DE000000000")
  IO.puts("Completed negative lookup")
end)
