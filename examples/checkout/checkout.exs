defmodule Checkout do
  @moduledoc """
  A small order-review service. Every call receives its client explicitly.
  The demo records decisions in an Agent. Use a durable transaction and a
  unique account and event key in a real checkout.
  """
  alias Avatcado.{
    BatchCompletedEvent,
    Error,
    VAT,
    ValidationCompletedEvent,
    ValidationFailedEvent,
    Webhook
  }

  def check(client, number) do
    case VAT.validate(client, number) do
      {:ok, result} ->
        decision(result)

      {:error, %Error{code: "invalid_vat_format"}} ->
        :correct_format

      {:error, %Error{kind: kind}}
      when kind in [:network, :timeout, :unavailable, :rate_limited] ->
        :retry_later

      {:error, %Error{}} ->
        :review
    end
  end

  defp decision(%{meta: %{stale: true}}), do: :review
  defp decision(%{meta: %{source_status: "fallback"}}), do: :review
  defp decision(%{data: %{valid: true}}), do: :verified
  defp decision(%{data: %{valid: false}}), do: :unregistered
  defp decision(%{error: _}), do: :review

  def start_link, do: Agent.start_link(fn -> %{} end)
  def count(store), do: Agent.get(store, &map_size/1)

  def receive_event(store, account, raw, headers, secret) do
    with {:ok, event} <- Webhook.verify(raw, headers, secret),
         key when is_binary(key) <- Webhook.event_key(event) do
      result =
        case event do
          %ValidationCompletedEvent{} -> decision(event)
          %ValidationFailedEvent{} -> :review
          %BatchCompletedEvent{} -> Enum.map(event.data.results, &decision/1)
        end

      Agent.get_and_update(store, fn records ->
        id = {account, key}

        if Map.has_key?(records, id) do
          {:duplicate, records}
        else
          {:recorded, Map.put(records, id, result)}
        end
      end)
    else
      nil -> :test
      {:error, _} -> :rejected
    end
  end
end
