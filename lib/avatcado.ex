defmodule Avatcado do
  @moduledoc """
  A process-safe client for VAT, GST, EORI, rates and webhook operations.

  Create one immutable client per account with `new/1`. Functions return
  `{:ok, %Avatcado.Response{}}` or `{:error, %Avatcado.Error{}}`.
  """

  alias Avatcado.{Client, Error, HTTP, Response}

  @version Mix.Project.config()[:version]
  @origin "https://api.avatcado.com"
  @options ~w(api_key base_url transport timeout total_timeout retries max_retry_delay on_attempt)a
  @type result(data, meta) :: {:ok, Response.t(data, meta)} | {:error, Error.t()}

  @doc "The installed client version."
  @spec version() :: String.t()
  def version, do: @version

  @doc "Build an isolated client. Timeouts and maximum retry delays are in milliseconds."
  @spec new(keyword()) :: {:ok, Client.t()} | {:error, Error.t()}
  def new(options) do
    with true <- valid_keys?(options, @options),
         key when is_binary(key) <- options[:api_key],
         true <- Regex.match?(~r/\A[!-~]{1,512}\z/, key),
         base when is_binary(base) <- Keyword.get(options, :base_url, @origin),
         origin = String.replace_suffix(base, "/", ""),
         true <- valid_origin?(origin),
         timeout when is_integer(timeout) and timeout in 1..4_294_967_295 <-
           Keyword.get(options, :timeout, 10_000),
         total when is_integer(total) and total in 1..4_294_967_295 <-
           Keyword.get(options, :total_timeout, 30_000),
         max_delay when is_integer(max_delay) and max_delay in 1..4_294_967_295 <-
           Keyword.get(options, :max_retry_delay, 5_000),
         retries when retries in 0..10 <- Keyword.get(options, :retries, 0),
         transport <- Keyword.get(options, :transport, HTTP),
         true <-
           is_function(transport, 1) or
             (is_atom(transport) and Code.ensure_loaded?(transport) and
                function_exported?(transport, :request, 1)),
         observer when is_nil(observer) or is_function(observer, 1) <- options[:on_attempt] do
      {:ok,
       %Client{
         api_key: key,
         base_url: origin,
         timeout: timeout,
         total_timeout: total,
         max_retry_delay: max_delay,
         retries: retries,
         transport: transport,
         on_attempt: observer
       }}
    else
      _ -> {:error, %Error{kind: :configuration}}
    end
  end

  @doc "Build a client, raising ArgumentError for invalid settings."
  @spec new!(keyword()) :: Client.t()
  def new!(options) do
    case new(options) do
      {:ok, client} -> client
      {:error, _} -> raise ArgumentError, "Invalid Avatcado client settings"
    end
  end

  @doc false
  def valid_keys?(options, allowed) do
    Keyword.keyword?(options) and
      length(options) == MapSet.size(MapSet.new(Keyword.keys(options))) and
      Enum.all?(Keyword.keys(options), &(&1 in allowed))
  end

  defp valid_origin?(@origin), do: true

  defp valid_origin?(origin) do
    Regex.match?(~r|\Ahttp://127\.0\.0\.1:[1-9][0-9]{0,4}\z|, origin) and
      URI.parse(origin).port <= 65_535
  end
end
