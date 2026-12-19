defmodule Avatcado.EORI do
  @moduledoc "EU and UK customs registration checks."
  alias Avatcado.{Client, Executor}

  @doc "Check a registration. Set cache to false to request a fresh check."
  @spec validate(Client.t(), String.t(), keyword()) ::
          Avatcado.result(Avatcado.EORIResult.t(), Avatcado.EORIMeta.t())
  def validate(client, number, opts \\ []) do
    if Executor.valid?(opts, [:cache]) and Executor.text?(number) and Executor.flag?(opts[:cache]) do
      Executor.call(
        client,
        :get,
        "/v1/eori/validate",
        opts,
        Avatcado.EORIResult,
        Avatcado.EORIMeta,
        eori_number: number,
        cache: opts[:cache]
      )
    else
      Executor.invalid()
    end
  end
end
