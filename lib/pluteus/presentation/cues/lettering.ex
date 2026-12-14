defmodule Pluteus.Presentation.Cues.Lettering do
  @moduledoc """
  Joins the pieces of a line that a script typesets a letter or a syllable at a time.

  Song lyrics and signs are often written this way: each piece at a point of its own, in
  several layers, beginning at a different moment, and redrawn for every frame of a
  movement. A piece belongs to the line before it where it stands next along the same row
  while that line is showing, and is a redrawing where the line already has it there.

  Such a script states no spaces, so a space is read where the gap between two pieces is
  wider than their letters account for (`Pluteus.Presentation.Registry.letter_widths/0`).
  Where every gap in a line is the same proportion of its letters, none is a space.
  """

  alias Pluteus.Presentation.Registry

  @typedoc """
  Text at a point. `x` is the edge of it that `side` names, `y` its top and `size` its type
  size, in the script's own units. `spans` is the text with its marks.
  """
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

  # Distances as proportions of the type size: how far off its row a piece may be, and the
  # widest gap inside a line.
  @row 0.5
  @gap 0.75

  # What reading a gap as a space adds to how badly a width of type fits a line.
  @spaced 0.03

  @doc """
  Each line as one piece about its centre, in the order the script begins them. A piece next
  to nothing is a line by itself, and keeps its side.
  """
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

  # The lines without those that repeat part of another over it and while it shows, as the
  # letters of a line do when they leave one at a time.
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

  # A letter's accents are written after it, and add nothing to its width.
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

  # The latest line is tried first, since a line may begin while the one before it is still
  # showing in the same place.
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

  # A line's pieces are held last first, each with how far along it stands from the one
  # before it.
  defp extended([], piece), do: [piece]

  defp extended([last | _rest] = pieces, piece) do
    between = advance(last, piece) * piece.size
    along = elem(piece.at, 0) - elem(last.at, 0)

    if beside?(last, piece) and along > between * 0.4 and along < between + piece.size * @gap,
      do: [Map.put(piece, :along, along) | pieces]
  end

  # A piece that the end of the line is only part of takes that part's place.
  defp completed(pieces, piece) do
    case Enum.split_while(pieces, &within?(piece, &1)) do
      {[], _pieces} -> nil
      {_parts, before} -> extended(before, piece)
    end
  end

  defp beside?(one, other),
    do: abs(elem(one.at, 1) - elem(other.at, 1)) < other.size * @row

  # The line has the piece where it stands, as one of its own, as several of them, or as
  # part of one. One of its own is then held where it is now, so that a line drawn anew for
  # each frame of a movement is followed.
  defp redrawn([], _piece), do: nil

  defp redrawn([held | rest] = pieces, piece) do
    cond do
      same?(held, piece) -> [%{held | at: piece.at} | rest]
      within?(held, piece) or spelled?(pieces, piece) -> pieces
      earlier = redrawn(rest, piece) -> [held | earlier]
      true -> nil
    end
  end

  # The same text a whole width along is the text said twice, and a narrow face draws it at
  # under half the widths held.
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

  # The pieces, from the last of these backwards, that make up the text.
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

  # How wide the type is drawn: the width that best explains every gap in the line as a
  # space or as none. A face may be narrower than the widths held, and is taken to be no
  # wider than its size.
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
