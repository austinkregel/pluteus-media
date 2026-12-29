defmodule PluteusWeb.Performance.Sql do
  @moduledoc "A query's text, laid out in lines and cut to where it differs from its neighbours."

  @token ~r/'(?:[^']|'')*'|"(?:[^"]|"")*"|[()]|[^\s()'"]+|\s+/
  @clause ~r/\A(?:SELECT|FROM|WHERE|INNER|LEFT|RIGHT|FULL|CROSS|GROUP|ORDER|HAVING|LIMIT|OFFSET|UNION|INTERSECT|EXCEPT|VALUES|SET|RETURNING|ON|AND|OR)\z/i
  @joined ~r/\A(?:AND|OR|ON)\z/i
  @opens ~r/\A(?:SELECT|WITH)\z/i
  @excerpt 120
  @lead 12

  @doc "The text as lines, each clause and each condition on its own, nested by its brackets."
  @spec lines(String.t()) :: [String.t()]
  def lines(sql) do
    tokens = @token |> Regex.scan(sql) |> List.flatten()

    %{line: line, lines: lines} =
      lay(tokens, %{line: "", lines: [], depth: 0, brackets: []})

    [line | lines] |> Enum.reverse() |> Enum.reject(&(String.trim(&1) == ""))
  end

  defp lay([], laid), do: laid

  defp lay(["(" | rest], laid) do
    case opening(rest) do
      true ->
        laid = %{laid | brackets: [:nested | laid.brackets], line: laid.line <> "("}
        lay(rest, broken(%{laid | depth: laid.depth + 1}))

      false ->
        lay(rest, %{laid | brackets: [:inline | laid.brackets], line: laid.line <> "("})
    end
  end

  defp lay([")" | rest], %{brackets: [:nested | brackets]} = laid) do
    laid = broken(%{laid | depth: laid.depth - 1, brackets: brackets})
    lay(rest, %{laid | line: laid.line <> ")"})
  end

  defp lay([")" | rest], laid),
    do: lay(rest, %{laid | brackets: Enum.drop(laid.brackets, 1), line: laid.line <> ")"})

  defp lay([token | rest], laid) do
    cond do
      String.trim(token) == "" -> lay(rest, spaced(laid))
      breaks?(token, laid) -> lay(rest, worded(broken(laid, token), token))
      true -> lay(rest, worded(laid, token))
    end
  end

  defp opening([first | rest]) do
    if String.trim(first) == "", do: opening(rest), else: first =~ @opens
  end

  defp opening([]), do: false

  defp breaks?(token, laid) do
    List.first(laid.brackets, :nested) == :nested and token =~ @clause and
      String.trim(laid.line) != "" and not (laid.line =~ ~r/\bUNION\s*\z/i)
  end

  defp worded(laid, token), do: %{laid | line: laid.line <> token}

  defp spaced(laid) do
    if String.trim(laid.line) == "", do: laid, else: %{laid | line: laid.line <> " "}
  end

  defp broken(laid, token \\ "") do
    further = if token =~ @joined, do: 1, else: 0

    %{
      laid
      | lines: [String.trim_trailing(laid.line) | laid.lines],
        line: String.duplicate("  ", laid.depth + further)
    }
  end

  @doc "The start of a text, or where it first differs from the others run from its line."
  @spec excerpt(String.t(), [String.t()]) :: String.t()
  def excerpt(sql, []), do: String.slice(sql, 0, @excerpt)

  def excerpt(sql, others) do
    same = others |> Enum.map(&:binary.longest_common_prefix([sql, &1])) |> Enum.max()
    shared = sql |> binary_part(0, same) |> whole_characters() |> String.length()

    if shared <= @lead,
      do: excerpt(sql, []),
      else: "… " <> String.slice(sql, shared - @lead, @excerpt)
  end

  defp whole_characters(bytes) do
    if String.valid?(bytes),
      do: bytes,
      else: bytes |> binary_part(0, byte_size(bytes) - 1) |> whole_characters()
  end
end
