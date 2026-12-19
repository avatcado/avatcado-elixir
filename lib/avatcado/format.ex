defmodule Avatcado.Format do
  @moduledoc """
  Optional local syntax screening. A recognized pattern does not establish
  registration. The validation client always submits the original value.
  """
  @type result :: :recognized | :malformed | :unsupported
  @eori_countries ~w(AT BE BG CY CZ DE DK EE ES FI FR GB GR HR HU IE IT LT LU LV MT NL PL PT RO SE SI SK XI)

  @doc "Check VAT or GST syntax. Includes check digits for Switzerland, Norway and Australia."
  @spec vat(term()) :: result()
  def vat(input) do
    number =
      input
      |> normalize()
      |> String.replace(~r/(?:MWST|TVA|IVA|MVA)\z/, "")
      |> String.replace(~r/\A(?:CHE|LI)(?=\d)/, "CH")
      |> String.replace(~r/\AABN(?=\d)/, "AU")

    case Regex.run(~r/\A([A-Z]{2})([A-Z0-9]+)\z/, number) do
      [_, country, id] -> check_vat(country, id)
      _ -> :malformed
    end
  end

  @doc "Check EORI syntax, including the longer UK identifier."
  @spec eori(term()) :: result()
  def eori(input) do
    number = input |> normalize() |> String.replace(~r/\AEL(?=\d)/, "GR")

    case Regex.run(~r/\A([A-Z]{2})([A-Z0-9]{1,15})\z/, number) do
      [_, "GB", id] -> if Regex.match?(~r/\A\d{12,15}\z/, id), do: :recognized, else: :malformed
      [_, country, _] when country in @eori_countries -> :recognized
      [_, _, _] -> :unsupported
      _ -> :malformed
    end
  end

  defp normalize(value) when is_binary(value) do
    if String.valid?(value) do
      value |> String.upcase() |> String.replace(~r/[\s\x{FEFF}.-]/u, "")
    else
      ""
    end
  end

  defp normalize(_), do: ""

  defp check_vat(country, id) do
    pattern =
      case country do
        "AT" -> ~r/\AU\d{8}\z/
        "BE" -> ~r/\A[01]\d{9}\z/
        "BG" -> ~r/\A\d{9,10}\z/
        c when c in ~w(HR IT LV AU) -> ~r/\A\d{11}\z/
        "CY" -> ~r/\A\d{8}[A-Z]\z/
        "CZ" -> ~r/\A\d{8,10}\z/
        c when c in ~w(DK FI HU LU MT SI) -> ~r/\A\d{8}\z/
        c when c in ~w(EE DE EL PT CH NO) -> ~r/\A\d{9}\z/
        "FR" -> ~r/\A[A-Z0-9]{2}\d{9}\z/
        "IE" -> ~r/\A(?:\d{7}[A-Z]{1,2}|\d[A-Z]\d{5}[A-Z])\z/
        c when c in ~w(LT XI GB) -> ~r/\A\d{9}(?:\d{3})?\z/
        "NL" -> ~r/\A\d{9}B\d{2}\z/
        c when c in ~w(PL SK) -> ~r/\A\d{10}\z/
        "RO" -> ~r/\A\d{2,10}\z/
        "ES" -> ~r/\A[A-Z0-9]\d{7}[A-Z0-9]\z/
        "SE" -> ~r/\A\d{12}\z/
        _ -> nil
      end

    cond do
      is_nil(pattern) -> :unsupported
      Regex.match?(pattern, id) and checksum?(country, id) -> :recognized
      true -> :malformed
    end
  end

  defp checksum?("CH", id), do: rem(weighted(id, [5, 4, 3, 2, 7, 6, 5, 4, 1]), 11) == 0
  defp checksum?("NO", id), do: rem(weighted(id, [3, 2, 7, 6, 5, 4, 3, 2, 1]), 11) == 0

  defp checksum?("AU", id),
    do: rem(weighted(id, [10, 1, 3, 5, 7, 9, 11, 13, 15, 17, 19]) - 10, 89) == 0

  defp checksum?(_, _), do: true

  defp weighted(id, weights) do
    id
    |> String.to_charlist()
    |> Enum.zip_with(weights, fn char, w -> (char - ?0) * w end)
    |> Enum.sum()
  end
end
