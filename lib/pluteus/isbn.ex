defmodule Pluteus.Isbn do
  @moduledoc "An ISBN read to its thirteen-digit form and checked."

  @doc "The thirteen-digit form of an ISBN, or `:malformed` where the value is not one."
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

  @doc "Whether a value that names no scheme claims to be an ISBN-13."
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
