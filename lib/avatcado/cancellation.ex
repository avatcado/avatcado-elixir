defmodule Avatcado.Cancellation do
  @moduledoc "An isolated cancellation signal for active exchanges and retry waits."
  @derive {Inspect, only: []}
  @enforce_keys [:ref]
  defstruct [:ref]
  @opaque t :: %__MODULE__{ref: reference()}

  @doc "Create a token and pass it as the cancellation option on one or more requests."
  @spec new() :: t()
  def new, do: %__MODULE__{ref: :atomics.new(1, signed: false)}

  @doc "Permanently cancel all operations using this token."
  @spec cancel(t()) :: :ok
  def cancel(%__MODULE__{ref: ref}), do: :atomics.put(ref, 1, 1)

  @doc "Return whether cancellation has been requested."
  @spec cancelled?(t() | nil) :: boolean()
  def cancelled?(nil), do: false
  def cancelled?(%__MODULE__{ref: ref}), do: :atomics.get(ref, 1) == 1
end
