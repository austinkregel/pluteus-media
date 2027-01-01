defmodule PluteusWeb.Words do
  @moduledoc "The grammar of the sentences a surface composes."

  @numbers ~w(one two three four five six seven eight nine ten eleven twelve)

  @first_strong_isolate <<0x2068::utf8>>
  @pop_directional_isolate <<0x2069::utf8>>

  @doc "A name isolated, so its direction is set by its own first strong character."
  @spec isolated(String.t()) :: String.t()
  def isolated(name) when is_binary(name),
    do: @first_strong_isolate <> name <> @pop_directional_isolate

  @doc "A count in words up to twelve, and in figures above."
  @spec number(non_neg_integer()) :: String.t()
  def number(count) when count in 1..12, do: Enum.at(@numbers, count - 1)
  def number(count) when is_integer(count) and count >= 0, do: Integer.to_string(count)

  @doc "A count in figures, with its thousands set apart."
  @spec figures(non_neg_integer()) :: String.t()
  def figures(count) when is_integer(count) and count >= 0,
    do: count |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+\z)/, ",")

  @sizes ~w(kB MB GB TB)

  @doc "A size in bytes, in the largest unit it fills."
  @spec size(non_neg_integer()) :: String.t()
  def size(1), do: "1 byte"
  def size(bytes) when is_integer(bytes) and bytes in 0..999, do: "#{bytes} bytes"
  def size(bytes) when is_integer(bytes) and bytes > 999, do: size(bytes / 1000, @sizes)

  defp size(amount, [_unit | [_ | _] = larger]) when amount >= 999.5,
    do: size(amount / 1000, larger)

  defp size(amount, [unit | _larger]) when amount < 9.95,
    do: "#{:erlang.float_to_binary(amount, decimals: 1)} #{unit}"

  defp size(amount, [unit | _larger]), do: "#{figures(round(amount))} #{unit}"

  @doc "A list joined as a sentence joins one."
  @spec listed([String.t(), ...]) :: String.t()
  def listed([one]), do: one

  def listed(several),
    do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)

  @doc "A stated date, said in words at the precision it was stated at."
  @spec date(String.t()) :: String.t()
  def date(<<year::binary-size(4)>> = stated) do
    if stated =~ ~r/\A\d{4}\z/, do: year, else: raise(ArgumentError, "#{stated} is not a date")
  end

  def date(<<year::binary-size(4), "-", _month::binary-size(2)>> = stated) do
    first = Date.from_iso8601!(stated <> "-01")
    "#{Calendar.strftime(first, "%B")} #{year}"
  end

  def date(<<year::binary-size(4), "-", _::binary-size(5)>> = stated) do
    day = Date.from_iso8601!(stated)
    "#{day.day} #{Calendar.strftime(day, "%B")} #{year}"
  end

  @doc "The sentence with its first letter raised."
  @spec capitalized(String.t()) :: String.t()
  def capitalized(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  @doc "The phrase with its first letter lowered."
  @spec lowercased(String.t()) :: String.t()
  def lowercased(<<first::utf8, rest::binary>>), do: String.downcase(<<first::utf8>>) <> rest
end
