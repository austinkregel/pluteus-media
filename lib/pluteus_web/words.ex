defmodule PluteusWeb.Words do
  @moduledoc """
  The small grammar every sentence a surface composes needs: a count said in words, a list
  joined as a person says one, and a sentence's first letter raised or lowered to suit
  where it stands.

  In one place because a page that says "Two pairs" and another that says "2 pairs" are a
  household reading two interfaces, and each of these was being written again wherever a
  sentence needed it.
  """

  @numbers ~w(one two three four five six seven eight nine ten eleven twelve)

  @doc """
  A count as it is said: in words up to twelve, where a person reads a number as a word,
  and in figures above it.
  """
  @spec number(non_neg_integer()) :: String.t()
  def number(count) when count in 1..12, do: Enum.at(@numbers, count - 1)
  def number(count) when is_integer(count) and count >= 0, do: Integer.to_string(count)

  @doc """
  A list joined as a person says one: "a, b and c".
  """
  @spec listed([String.t(), ...]) :: String.t()
  def listed([one]), do: one

  def listed(several),
    do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)

  @doc """
  The sentence with its first letter raised, for where it begins one.
  """
  @spec capitalized(String.t()) :: String.t()
  def capitalized(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  @doc """
  The phrase with its first letter lowered, for where it continues a sentence.
  """
  @spec lowercased(String.t()) :: String.t()
  def lowercased(<<first::utf8, rest::binary>>), do: String.downcase(<<first::utf8>>) <> rest
end
