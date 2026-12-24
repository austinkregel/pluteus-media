defmodule Pluteus.Presentation.Cues.Lettering do
  @moduledoc "Joins the pieces of a line that a script typesets a letter or a syllable at a time."

  alias Pluteus.Presentation.Registry

  @typedoc "Text at a point, with its place, its size and its marked spans."
  @type piece :: %{
          required(:from) => non_neg_integer(),
          required(:to) => non_neg_integer(),
          required(:x) => float(),
          required(:y) => float(),
          required(:side) => :left | :center | :right,
          required(:size) => float(),
          required(:text) => String.t(),
          required(:spans) => [{marks(), String.t()}],
          optional(atom()) => term()
        }

  @typep marks :: {boolean(), boolean(), boolean()}

  @row 0.5
  @gap 0.75

  @spaced 0.03

  @doc "Each line as one piece about its centre, in the order the script begins them."
  @spec lines([piece()]) :: [piece()]
  def lines(pieces) do
    widths = Registry.letter_widths()

    pieces
    |> Enum.map(&measured(&1, width(&1.text, widths)))
    |> Enum.reduce([], &place/2)
    |> Enum.reverse()
    |> Enum.map(&line(&1, widths))
    |> whole(widths)
  end

  defp whole(lines, widths) do
    long = for line <- lines, String.length(line.text) > 1, do: {line, width(line.text, widths)}

    Enum.reject(lines, fn part -> Enum.any?(long, &part?(part, &1)) end)
  end

  defp part?(part, {line, width}) do
    part.text != line.text and part.from >= line.from and part.to <= line.to and
      abs(part.y - line.y) < line.size and abs(part.x - line.x) < width * line.size / 2 and
      String.contains?(line.text, part.text)
  end

  defp measured(piece, width) do
    half = width * piece.size / 2
    middle = piece.x + %{left: half, center: 0, right: -half}[piece.side]

    Map.merge(piece, %{middle: middle, at: {middle, piece.y}, width: width})
  end

  defp width(text, %{letters: letters, any_other: other}) do
    text
    |> String.normalize(:nfd)
    |> String.graphemes()
    |> Enum.map(fn grapheme ->
      {letter, _accents} = String.next_codepoint(grapheme)
      Map.get(letters, letter, other)
    end)
    |> Enum.sum()
  end

  defp place(piece, lines) do
    case Enum.split_while(lines, &(added(&1, piece) == nil)) do
      {_all, []} -> [%{from: piece.from, to: piece.to, pieces: [piece]} | lines]
      {later, [line | earlier]} -> later ++ [added(line, piece) | earlier]
    end
  end

  defp added(line, piece) when piece.from > line.to or piece.to < line.from, do: nil

  defp added(line, piece) do
    pieces =
      redrawn(line.pieces, piece) || completed(line.pieces, piece) ||
        extended(line.pieces, piece)

    pieces &&
      %{from: min(line.from, piece.from), to: max(line.to, piece.to), pieces: pieces}
  end

  defp extended([], piece), do: [piece]

  defp extended([last | _rest] = pieces, piece) do
    between = advance(last, piece) * piece.size
    along = elem(piece.at, 0) - elem(last.at, 0)

    if beside?(last, piece) and along > between * 0.4 and along < between + piece.size * @gap,
      do: [Map.put(piece, :along, along) | pieces]
  end

  defp completed(pieces, piece) do
    case Enum.split_while(pieces, &within?(piece, &1)) do
      {[], _pieces} -> nil
      {_parts, before} -> extended(before, piece)
    end
  end

  defp beside?(one, other),
    do: abs(elem(one.at, 1) - elem(other.at, 1)) < other.size * @row

  defp redrawn([], _piece), do: nil

  defp redrawn([held | rest] = pieces, piece) do
    cond do
      same?(held, piece) -> [%{held | at: piece.at} | rest]
      within?(held, piece) or spelled?(pieces, piece) -> pieces
      earlier = redrawn(rest, piece) -> [held | earlier]
      true -> nil
    end
  end

  defp same?(held, piece),
    do: held.text == piece.text and over?(held, piece, held.width * 0.4)

  defp within?(held, piece) do
    held.text != piece.text and String.contains?(held.text, piece.text) and
      over?(held, piece, held.width * 0.5)
  end

  defp over?(held, piece, reach),
    do: beside?(held, piece) and apart(elem(held.at, 0), piece) < reach

  defp spelled?([last | _rest] = pieces, piece) do
    case spelling(pieces, piece.text) do
      [_first, _second | _more] = letters ->
        middle = (elem(last.at, 0) + elem(List.last(letters).at, 0)) / 2

        beside?(last, piece) and apart(middle, piece) < max(piece.width / 2, @row)

      _one_or_none ->
        false
    end
  end

  defp spelling(_pieces, ""), do: []
  defp spelling([], _text), do: nil

  defp spelling([last | rest], text) do
    if String.ends_with?(text, last.text) do
      letters = spelling(rest, String.replace_suffix(text, last.text, ""))
      letters && [last | letters]
    end
  end

  defp apart(x, piece), do: abs(x - elem(piece.at, 0)) / piece.size

  defp line(%{pieces: [piece]} = line, _widths), do: finished(piece, line)

  defp line(line, widths) do
    [first | rest] = pieces = Enum.reverse(line.pieces)
    last = List.last(pieces)
    gaps = for {one, next} <- Enum.zip(pieces, rest), do: {next.along, advance(one, next)}

    space = width(" ", widths)
    scale = scale(gaps, space, first.size)

    spans =
      gaps
      |> Enum.zip(rest)
      |> Enum.flat_map(fn {gap, next} ->
        if spaced?(gap, space, scale), do: spaced(next.spans), else: next.spans
      end)

    left = first.middle - first.width * scale / 2
    along = rest |> Enum.map(& &1.along) |> Enum.sum()
    right = first.middle + along + last.width * scale / 2

    finished(
      %{first | x: (left + right) / 2, side: :center, spans: first.spans ++ spans},
      line
    )
  end

  defp finished(piece, line) do
    piece
    |> Map.drop([:at, :middle, :width, :along])
    |> Map.merge(%{from: line.from, to: line.to, text: Enum.map_join(piece.spans, &elem(&1, 1))})
  end

  defp spaced([{marks, text} | rest]), do: [{marks, " " <> text} | rest]

  defp spaced?({along, advance}, space, scale), do: along / scale - advance > space / 2

  defp scale(gaps, space, size) do
    gaps
    |> Enum.flat_map(fn {along, advance} -> [along / advance, along / (advance + space)] end)
    |> Enum.map(&min(&1, size))
    |> Enum.uniq()
    |> Enum.min_by(&{misfit(gaps, space, &1), -&1})
  end

  defp misfit(gaps, space, scale) do
    for {along, advance} = gap <- gaps, reduce: 0.0 do
      total ->
        if spaced?(gap, space, scale),
          do: total + abs(along / scale - advance - space) + @spaced,
          else: total + abs(along / scale - advance)
    end
  end

  defp advance(one, next), do: (one.width + next.width) / 2
end
