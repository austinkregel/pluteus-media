defmodule Pluteus.Isbn do
  @moduledoc """
  An ISBN read to one form and checked (spec-05 §4.4).

  An ISBN-13 checks modulo 10, its digits weighted alternately one and three, and an
  ISBN-10 modulo 11, its digits weighted ten down to one with `X` standing for ten; the
  length decides which. Hyphens and spaces are how an ISBN is displayed and are not part
  of it.

  **One form, the thirteen-digit one.** An ISBN-10 is the same identifier as the ISBN-13
  made by prefixing 978 to its first nine digits and computing the check digit again, so
  a book whose package states one form and a corpus that states the other agree on one
  value.

  Validation establishes form and never reference: a well-formed ISBN naming another book
  is still well formed.
  """

  @doc """
  The thirteen-digit form of an ISBN, or `:malformed` where the value is not one: the
  wrong length, a character that is no digit, or a check digit that does not agree.
  """
  @spec form(String.t()) :: {:ok, String.t()} | :malformed
  def form(value) do
    case value |> String.replace(["-", " "], "") |> String.upcase() do
      <<digits::binary-12, check::binary-1>> = isbn ->
        if digits?(isbn) and check_13(digits) == check, do: {:ok, isbn}, else: :malformed

      <<digits::binary-9, check::binary-1>> ->
        if digits?(digits) and check_10(digits) == check,
          do: {:ok, "978" <> digits <> check_13("978" <> digits)},
          else: :malformed

      _another_length ->
        :malformed
    end
  end

  @doc """
  Whether a value that names no scheme claims to be an ISBN-13: thirteen digits, once
  displayed hyphens and spaces are set aside, beginning with one of `prefixes`. Those are
  the prefixes the EAN system gives to books, so a number beginning with one is an ISBN,
  checked or not.
  """
  @spec claims_13?(String.t(), [String.t()]) :: boolean()
  def claims_13?(value, prefixes) do
    stripped = String.replace(value, ["-", " "], "")

    byte_size(stripped) == 13 and digits?(stripped) and
      Enum.any?(prefixes, &String.starts_with?(stripped, &1))
  end

  defp digits?(value), do: value =~ ~r/\A[0-9]+\z/

  defp check_13(twelve) do
    sum =
      twelve
      |> String.graphemes()
      |> Enum.with_index()
      |> Enum.reduce(0, fn {digit, index}, sum ->
        sum + String.to_integer(digit) * if(rem(index, 2) == 0, do: 1, else: 3)
      end)

    Integer.to_string(rem(10 - rem(sum, 10), 10))
  end

  defp check_10(nine) do
    sum =
      nine
      |> String.graphemes()
      |> Enum.with_index()
      |> Enum.reduce(0, fn {digit, index}, sum ->
        sum + String.to_integer(digit) * (10 - index)
      end)

    case rem(11 - rem(sum, 11), 11) do
      10 -> "X"
      check -> Integer.to_string(check)
    end
  end
end
