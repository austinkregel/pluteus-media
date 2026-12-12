defmodule PluteusWeb.Words do
  @moduledoc """
  The small grammar every sentence a surface composes needs: a count said in words, a list
  joined as a person says one, a sentence's first letter raised or lowered to suit where
  it stands, and a name set apart from the words around it.

  In one place because a page that says "Two pairs" and another that says "2 pairs" are a
  household reading two interfaces.
  """

  @numbers ~w(one two three four five six seven eight nine ten eleven twelve)

  # FIRST STRONG ISOLATE and POP DIRECTIONAL ISOLATE ([UAX9] §2.4).
  @first_strong_isolate <<0x2068::utf8>>
  @pop_directional_isolate <<0x2069::utf8>>

  @doc """
  A name as a composed sentence carries it: isolated, so its direction is set by its own
  first strong character rather than by the sentence's language ([spec-10] §7). A passage
  quoted from a work is set among the interface's words the same way, and is isolated
  alike.

  A name in a right-to-left script ending in punctuation is otherwise read into the words
  that follow it, and "שלום!, credited on 1 release" shows its exclamation mark on the
  wrong side. The isolate is the one form that holds wherever a sentence goes — text,
  an attribute, an announcement — so a name entering a sentence composed in code is
  isolated here, and a name a template places in its own prose is wrapped in `<bdi>`,
  which is the same isolate as markup.

  A name standing alone in an element is not isolated. The element takes its direction
  from the name, with `dir="auto"`, and that reads the first letter outside any isolate:
  a name already isolated would leave it nothing to read.
  """
  @spec isolated(String.t()) :: String.t()
  def isolated(name) when is_binary(name),
    do: @first_strong_isolate <> name <> @pop_directional_isolate

  @doc """
  A count as it is said: in words up to twelve, where a person reads a number as a word,
  and in figures above it.
  """
  @spec number(non_neg_integer()) :: String.t()
  def number(count) when count in 1..12, do: Enum.at(@numbers, count - 1)
  def number(count) when is_integer(count) and count >= 0, do: Integer.to_string(count)

  @doc """
  A large count in figures, with its thousands set apart: "52,169,568".
  """
  @spec figures(non_neg_integer()) :: String.t()
  def figures(count) when is_integer(count) and count >= 0,
    do: count |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+\z)/, ",")

  @doc """
  A list joined as a person says one: "a, b and c".
  """
  @spec listed([String.t(), ...]) :: String.t()
  def listed([one]), do: one

  def listed(several),
    do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)

  @doc """
  A date as it is stated, said in words at the precision it was stated at: `1943` is a
  year, `1943-03` is March 1943 and `1943-03-14` is 14 March 1943.

  Those are the three forms a date is recorded in, from a file's tags or a member's
  correction, so anything else raises rather than being shown as it came.
  """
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
