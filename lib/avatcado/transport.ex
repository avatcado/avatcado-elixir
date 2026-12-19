defmodule Avatcado.Transport do
  @moduledoc """
  A trusted transport performs one exchange and must never retry, redirect or log credentials.
  Use a module implementing this behaviour or a one-argument function.
  """
  alias Avatcado.{Cancellation, HTTPResponse, Request}

  @type result ::
          {:ok, HTTPResponse.t()} | {:error, :network | :timeout | :cancelled | :invalid_response}
  @type t :: module() | (Request.t() -> result())
  @callback request(Request.t()) :: result()

  @doc false
  def exchange(Avatcado.HTTP, request), do: Avatcado.HTTP.request(request)

  def exchange(adapter, request) do
    # Isolate application adapters. A failing adapter can otherwise leak
    # credentials through an exception or keep running after cancellation.
    owner = self()
    tag = make_ref()
    deadline = clock() + request.timeout

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.flag(:sensitive, true)

        value =
          try do
            if is_atom(adapter), do: adapter.request(request), else: adapter.(request)
          catch
            _, _ -> {:error, :network}
          end

        send(owner, {tag, value})
      end)

    while_owned(fn -> await(pid, monitor, tag, request.cancellation, deadline) end, fn ->
      Process.exit(pid, :kill)
    end)
  end

  # A monitored child outlives its caller. Monitor in the other direction too,
  # without linking a failing adapter to the application process.
  @doc false
  def while_owned(wait, cancel) do
    owner = self()

    guard =
      spawn(fn ->
        ref = Process.monitor(owner)

        receive do
          :finished -> :ok
          {:DOWN, ^ref, :process, ^owner, _reason} -> cancel.()
        end
      end)

    try do
      wait.()
    after
      send(guard, :finished)
    end
  end

  defp await(pid, monitor, tag, cancellation, deadline) do
    remaining = deadline - clock()

    cond do
      Cancellation.cancelled?(cancellation) ->
        stop(pid, monitor, tag)
        {:error, :cancelled}

      remaining <= 0 ->
        stop(pid, monitor, tag)
        {:error, :timeout}

      true ->
        receive do
          {^tag, value} ->
            Process.demonitor(monitor, [:flush])

            case value do
              {:ok, %HTTPResponse{}} ->
                value

              {:error, reason}
              when reason in [:timeout, :network, :cancelled, :invalid_response] ->
                value

              _ ->
                {:error, :invalid_response}
            end

          {:DOWN, ^monitor, :process, ^pid, _} ->
            {:error, :network}
        after
          min(10, remaining) -> await(pid, monitor, tag, cancellation, deadline)
        end
    end
  end

  defp stop(pid, monitor, tag) do
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    end

    receive do
      {^tag, _} -> :ok
    after
      0 -> :ok
    end
  end

  defp clock, do: System.monotonic_time(:millisecond)
end

defmodule Avatcado.HTTP do
  @moduledoc false
  @behaviour Avatcado.Transport
  alias Avatcado.{Cancellation, Decoder, HTTPResponse, Transport}
  @max_bytes 16 * 1024 * 1024

  # A separate profile prevents ambient cookies, proxies or pool settings
  # from affecting signed API traffic in applications that also use httpc.
  def start_link do
    with {:ok, pid} <- :httpc.start_standalone(profile: :avatcado) do
      Process.register(pid, __MODULE__)
      {:ok, pid}
    end
  end

  @impl true
  def request(req) do
    deadline = System.monotonic_time(:millisecond) + req.timeout
    profile = Process.whereis(__MODULE__)

    headers =
      for {name, value} <- req.headers,
          name != "content-type",
          do: {String.to_charlist(name), String.to_charlist(value)}

    url = String.to_charlist(req.url)

    data =
      case req.method do
        method when method in [:put, :post] ->
          {url, headers, ~c"application/json", req.body || ""}

        _ ->
          {url, headers}
      end

    options = [
      timeout: req.timeout,
      connect_timeout: req.timeout,
      autoretry: 0,
      autoredirect: false
    ]

    options =
      if String.starts_with?(req.url, "https://"),
        do: [{:ssl, :httpc.ssl_verify_host_options(true)} | options],
        else: options

    delivery = [sync: false, body_format: :binary, max_body_size: @max_bytes]

    case :httpc.request(req.method, data, options, delivery, profile) do
      {:ok, id} ->
        Transport.while_owned(fn -> await(id, profile, req.cancellation, deadline) end, fn ->
          :httpc.cancel_request(id, profile)
        end)

      _ ->
        {:error, :network}
    end
  catch
    _, _ -> {:error, :network}
  end

  defp await(id, profile, cancellation, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      Cancellation.cancelled?(cancellation) ->
        :httpc.cancel_request(id, profile)
        {:error, :cancelled}

      remaining <= 0 ->
        :httpc.cancel_request(id, profile)
        {:error, :timeout}

      true ->
        receive do
          {:http, {^id, {{_, status, _}, headers, raw}}} when byte_size(raw) <= @max_bytes ->
            values = Decoder.normalize_headers(headers)

            {:ok, %HTTPResponse{status: status, headers: values, body: raw}}

          {:http, {^id, {:error, :body_too_big}}} ->
            {:error, :invalid_response}

          {:http, {^id, {:error, :timeout}}} ->
            {:error, :timeout}

          {:http, {^id, {:error, _}}} ->
            {:error, :network}

          {:http, {^id, _}} ->
            {:error, :invalid_response}
        after
          min(remaining, 10) -> await(id, profile, cancellation, deadline)
        end
    end
  end
end
