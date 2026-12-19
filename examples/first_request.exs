defmodule FirstRequest do
  alias Avatcado.{Error, VAT}

  def run(key, transport \\ Avatcado.HTTP)

  def run("avat_test_" <> suffix = key, transport) when byte_size(suffix) > 0 do
    client = Avatcado.new!(api_key: key, transport: transport, timeout: 5000)

    case VAT.validate(client, "DE111111111") do
      {:ok, %{data: %{valid: valid}, meta: %{mode: "test"}}} -> {:ok, valid}
      {:error, %Error{kind: kind}} when kind in [:network, :unavailable, :timeout] -> :retry_later
      _ -> :review
    end
  end

  def run(_, _), do: :invalid_key
end
