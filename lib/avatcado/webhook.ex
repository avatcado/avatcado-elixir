defmodule Avatcado.Webhook do
  @moduledoc """
  Authenticate webhook deliveries locally, before JSON parsing.

  Preserve the exact request bytes and the original list of headers, including
  duplicates. Record the signed event key and the corresponding business change
  in one transaction. Scope the key to your account.
  """
  alias Avatcado.{
    BatchCompletedEvent,
    Decoder,
    Error,
    TestEvent,
    ValidationCompletedEvent,
    ValidationFailedEvent
  }

  @events %{
    "test" => TestEvent,
    "validation.completed" => ValidationCompletedEvent,
    "validation.failed" => ValidationFailedEvent,
    "batch.completed" => BatchCompletedEvent
  }
  @header ~r/\Ax-(avatcado|vatly)-(signature|timestamp|event|delivery-id)\z/
  @type event ::
          TestEvent.t()
          | ValidationCompletedEvent.t()
          | ValidationFailedEvent.t()
          | BatchCompletedEvent.t()
  @type headers ::
          [{String.t(), String.t() | [String.t()]}]
          | %{optional(String.t()) => String.t() | [String.t()]}

  @doc """
  Verify the signature and timestamp. The default tolerance is 300 seconds
  in either direction. A narrower tolerance is allowed. Only use the Unix
  seconds option :now with a trusted clock, for example in a test.
  """
  @spec verify(binary(), headers(), String.t(), keyword()) :: {:ok, event()} | {:error, Error.t()}
  def verify(raw, headers, secret, opts \\ []) do
    true = is_binary(raw) and byte_size(raw) <= 16 * 1024 * 1024
    true = is_binary(secret) and String.trim(secret) != ""
    true = Avatcado.valid_keys?(opts, [:now, :tolerance])
    now = Keyword.get(opts, :now, System.system_time(:second))
    limit = Keyword.get(opts, :tolerance, 300)
    true = is_integer(now) and limit in 0..300
    fields = extract(headers)
    stamp = Map.fetch!(fields, "timestamp")
    "sha256=" <> hex = Map.fetch!(fields, "signature")
    true = Regex.match?(~r/\A[1-9][0-9]{0,11}\z/, stamp) and byte_size(hex) == 64
    true = abs(now - String.to_integer(stamp)) <= limit
    {:ok, supplied} = Base.decode16(hex, case: :lower)
    expected = :crypto.mac(:hmac, :sha256, secret, [stamp, ".", raw])
    true = :crypto.hash_equals(expected, supplied)
    payload = Decoder.parse(raw)
    event = Map.fetch!(payload, "event")
    true = fields["event"] in [nil, event]
    true = event == "validation.failed" or not Map.has_key?(payload, "error")
    {:ok, Decoder.record(Map.fetch!(@events, event), payload)}
  catch
    _, _ -> {:error, %Error{kind: :invalid_webhook}}
  end

  @doc "A stable, signed key across delivery attempts. Synthetic tests have no business key."
  @spec event_key(event()) :: String.t() | nil
  def event_key(%TestEvent{}), do: nil
  def event_key(%BatchCompletedEvent{data: data}), do: "batch:" <> data.batch_id

  def event_key(%kind{meta: meta}) when kind in [ValidationCompletedEvent, ValidationFailedEvent],
    do: "validation:" <> meta.request_id

  defp extract(headers) when is_map(headers) or is_list(headers) do
    fields =
      Enum.reduce(headers, %{"avatcado" => %{}, "vatly" => %{}}, fn {name, values}, acc ->
        case Regex.run(@header, String.downcase(name, :ascii)) do
          [_, family, field] ->
            value =
              case values do
                [one] -> one
                v -> v
              end

            true =
              is_binary(value) and Regex.match?(~r/\A[!-~]+\z/, value) and
                not String.contains?(value, ",")

            false = Map.has_key?(acc[family], field)
            put_in(acc, [family, field], value)

          nil ->
            acc
        end
      end)

    for {_, group} <- fields do
      true = Map.has_key?(group, "timestamp") == Map.has_key?(group, "signature")
    end

    Map.merge(fields["avatcado"], fields["vatly"], fn _, a, b ->
      true = a == b
      a
    end)
  end
end
