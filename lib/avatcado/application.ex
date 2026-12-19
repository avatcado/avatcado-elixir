defmodule Avatcado.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Inets 9.6 introduced autoretry: 0. Earlier releases can silently
    # repeat a 503 response with Retry-After, including a submitted job.
    version =
      Application.spec(:inets, :vsn)
      |> to_string()
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)

    if version < [9, 6] do
      {:error, "Avatcado requires Erlang/OTP 28.4 or newer"}
    else
      profile = %{id: Avatcado.HTTP, start: {Avatcado.HTTP, :start_link, []}}
      Supervisor.start_link([profile], strategy: :one_for_one, name: Avatcado.Supervisor)
    end
  end
end
