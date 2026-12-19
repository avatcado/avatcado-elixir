defmodule Avatcado.TransportTest do
  use ExUnit.Case, async: true

  alias Avatcado.{Cancellation, Error, VAT, Webhooks}

  setup do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, packet: :http_bin])

    {:ok, port} = :inet.port(listener)
    origin = "http://127.0.0.1:#{port}"

    client =
      Avatcado.new!(api_key: "avat_test_sdk_fixture", base_url: origin, retries: 1, timeout: 2000)

    %{listener: listener, origin: origin, client: client}
  end

  defp accept!(listener) do
    {:ok, socket} = :gen_tcp.accept(listener, 2000)
    {:ok, {:http_request, :POST, _, _}} = :gen_tcp.recv(socket, 0, 2000)
    read_headers(socket, 0)
    socket
  end

  defp read_headers(socket, count) do
    case :gen_tcp.recv(socket, 0, 2000) do
      {:ok, :http_eoh} ->
        :ok = :inet.setopts(socket, packet: :raw)
        if count > 0, do: {:ok, _} = :gen_tcp.recv(socket, count, 2000)

      {:ok, {:http_header, _, :"Content-Length", _, value}} ->
        read_headers(socket, String.to_integer(value))

      {:ok, {:http_header, _, _, _, _}} ->
        read_headers(socket, count)
    end
  end

  test "OTP never retries a refused write or follows an HTTP redirect", %{
    listener: listener,
    origin: origin,
    client: client
  } do
    for {status, header} <- [{503, "Retry-After: 0"}, {307, "Location: #{origin}/elsewhere"}] do
      task = Task.async(fn -> VAT.submit(client, "DE111111111") end)
      socket = accept!(listener)

      :ok =
        :gen_tcp.send(
          socket,
          "HTTP/1.1 #{status} Error\r\n#{header}\r\nConnection: close\r\nContent-Length: 2\r\n\r\n{}"
        )

      :ok = :gen_tcp.close(socket)
      assert {:error, %Error{status: ^status, retryable: false}} = Task.await(task)
      assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
    end
  end

  test "a disconnected receiver cannot replay an ambiguous write", %{
    listener: listener,
    client: client
  } do
    task = Task.async(fn -> Webhooks.test(client) end)
    socket = accept!(listener)
    :ok = :gen_tcp.close(socket)
    assert {:error, %Error{kind: :network, retryable: false}} = Task.await(task)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
  end

  test "cancelling an active HTTP request ends the wait", %{listener: listener, client: client} do
    token = Cancellation.new()
    task = Task.async(fn -> Webhooks.test(client, cancellation: token) end)
    socket = accept!(listener)
    Cancellation.cancel(token)
    assert {:error, %Error{kind: :cancelled}} = Task.await(task, 1000)
    :ok = :gen_tcp.close(socket)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
  end

  test "OTP retains ambiguity in repeated retry headers", %{listener: listener, client: client} do
    body =
      JSON.encode!(%{
        error: %{code: "burst_limit_exceeded", message: "wait"},
        meta: %{request_id: "trace"}
      })

    task = Task.async(fn -> VAT.submit(%{client | retries: 0}, "DE111111111") end)
    socket = accept!(listener)

    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 429 Rate Limited\r\nRetry-After: 3600\r\nRetry-After: 0\r\nConnection: close\r\nContent-Length: #{byte_size(body)}\r\n\r\n#{body}"
      )

    :ok = :gen_tcp.close(socket)
    assert {:error, %Error{status: 429, retryable: false}} = Task.await(task)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
  end

  test "an abandoned HTTP caller closes its outstanding socket", %{
    listener: listener,
    client: client
  } do
    caller = Task.async(fn -> Webhooks.test(client) end)
    socket = accept!(listener)
    Task.shutdown(caller, :brutal_kill)
    assert {:error, :closed} = :gen_tcp.recv(socket, 0, 700)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
  end

  test "OTP refuses oversized replies before reading an entire body", %{
    listener: listener,
    client: client
  } do
    caller = Task.async(fn -> Webhooks.test(%{client | timeout: 500}) end)
    socket = accept!(listener)

    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 200 OK\r\nContent-Length: 16777217\r\nConnection: close\r\n\r\n{}"
      )

    assert {:error, %Error{kind: :invalid_response, retryable: false}} = Task.await(caller)
    assert {:error, :closed} = :gen_tcp.recv(socket, 0, 700)
  end
end
