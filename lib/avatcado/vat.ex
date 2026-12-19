defmodule Avatcado.VAT do
  @moduledoc """
  Direct and queued VAT and GST validation.

  A requester normally disables cache and fallback. Omit a flag or pass nil
  to retain the server's default, or pass true or false to override it.
  """
  alias Avatcado.{Client, Executor}
  @options [:requester_vat_number, :cache, :fallback]

  @doc "Check one number. A completed negative result is still a success tuple."
  @spec validate(Client.t(), String.t(), keyword()) ::
          Avatcado.result(Avatcado.VATResult.t(), Avatcado.VATMeta.t())
  def validate(client, number, opts \\ []) do
    submit_request(
      client,
      :get,
      "/v1/validate",
      :vat_number,
      number,
      opts,
      Avatcado.VATResult,
      Avatcado.VATMeta,
      200
    )
  end

  @doc "Check up to 50 entries. Results preserve input order, duplicates and per-number errors."
  @spec validate_batch(Client.t(), [String.t()], keyword()) ::
          Avatcado.result(Avatcado.BatchResult.t(), Avatcado.BatchMeta.t())
  def validate_batch(client, numbers, opts \\ []) do
    submit_request(
      client,
      :post,
      "/v1/validate/batch",
      :vat_numbers,
      numbers,
      opts,
      Avatcado.BatchResult,
      Avatcado.BatchMeta,
      200
    )
  end

  @doc "Queue one job. Its request ID matches the signed callback."
  @spec submit(Client.t(), String.t(), keyword()) ::
          Avatcado.result(Avatcado.Submission.t(), Avatcado.RequestInfo.t())
  def submit(client, number, opts \\ []) do
    submit_request(
      client,
      :post,
      "/v1/validate/async",
      :vat_number,
      number,
      opts,
      Avatcado.Submission,
      Avatcado.RequestInfo,
      202
    )
  end

  @doc "Queue up to 200 Pro or 1000 Business entries. Inspect inline rejections."
  @spec submit_batch(Client.t(), [String.t()], keyword()) ::
          Avatcado.result(Avatcado.BatchSubmission.t(), Avatcado.RequestInfo.t())
  def submit_batch(client, numbers, opts \\ []) do
    submit_request(
      client,
      :post,
      "/v1/validate/async/batch",
      :vat_numbers,
      numbers,
      opts,
      Avatcado.BatchSubmission,
      Avatcado.RequestInfo,
      202
    )
  end

  defp submit_request(client, method, path, field, input, opts, data, meta, status) do
    if Executor.valid?(opts, @options) and valid_input?(field, input, status) and
         Executor.flag?(opts[:cache]) and Executor.flag?(opts[:fallback]) and
         (is_nil(opts[:requester_vat_number]) or Executor.text?(opts[:requester_vat_number])) do
      fields = [
        {field, input},
        requester_vat_number: opts[:requester_vat_number],
        cache: opts[:cache],
        fallback: opts[:fallback]
      ]

      Executor.call(client, method, path, opts, data, meta, fields, expected: status)
    else
      Executor.invalid()
    end
  end

  defp valid_input?(:vat_number, input, _), do: Executor.text?(input)

  defp valid_input?(:vat_numbers, input, status) do
    max = if status == 202, do: 1000, else: 50
    is_list(input) and length(input) in 1..max and Enum.all?(input, &Executor.text?/1)
  end
end
