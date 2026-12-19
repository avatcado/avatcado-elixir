defmodule Avatcado.MixProject do
  use Mix.Project

  def project do
    [
      app: :avatcado,
      version: "0.1.0",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      deps: [],
      description: "Official Avatcado client for VAT, GST, EORI and signed webhooks",
      source_url: "https://github.com/avatcado/avatcado-elixir",
      package: [
        licenses: ["MIT"],
        maintainers: ["Remco de Jongh"],
        links: %{
          "GitHub" => "https://github.com/avatcado/avatcado-elixir",
          "API" => "https://docs.avatcado.com"
        },
        files: ~w(lib mix.exs README.md CHANGELOG.md SECURITY.md LICENSE)
      ]
    ]
  end

  def application do
    [extra_applications: [:crypto, :public_key, :ssl, :inets], mod: {Avatcado.Application, []}]
  end
end
