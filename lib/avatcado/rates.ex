defmodule Avatcado.Rates do
  @moduledoc "Standard and additional tax rates in percentage points."
  alias Avatcado.{Client, Executor, RatesMeta, VATRate}

  @doc "List rates for supported countries."
  @spec list(Client.t(), keyword()) :: Avatcado.result([VATRate.t()], RatesMeta.t())
  def list(client, opts \\ []),
    do: Executor.call(client, :get, "/v1/rates", opts, {:array, VATRate}, RatesMeta)

  @doc "Retrieve rates for one two-letter country code."
  @spec get(Client.t(), String.t(), keyword()) :: Avatcado.result(VATRate.t(), RatesMeta.t())
  def get(client, country, opts \\ []) do
    if is_binary(country) and Regex.match?(~r/\A[a-zA-Z]{2}\z/, country) do
      Executor.call(
        client,
        :get,
        "/v1/rates/" <> String.upcase(country),
        opts,
        VATRate,
        RatesMeta,
        [],
        template: "/v1/rates/{country_code}"
      )
    else
      Executor.invalid()
    end
  end
end
