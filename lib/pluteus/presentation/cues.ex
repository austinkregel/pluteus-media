defmodule Pluteus.Presentation.Cues do
  @moduledoc """
  Converts an Advanced SubStation Alpha script to WebVTT ([spec-10] §11.5).

  Keeps the text, the timing, the placement, and bold, italic and underline. Drops faces,
  sizes and colours, which are the person's own setting (§17.4), and drops drawings, hidden
  text and comments.

  A line repeated while it is still showing is one cue, placed where it was first put, and
  a line typeset in pieces is one cue (`Pluteus.Presentation.Cues.Lettering`). A line that
  moves is placed where it ends, or where it starts if it stands there for more than half
  its time. Text at a point that shows for under a fifth of a second is dropped.
  """

  alias Pluteus.Presentation.Cues.Lettering

  # PlayResX and PlayResY where the script states neither.
  @picture {384, 288}

  # The milliseconds text at a point has to show for.
  @read 200

  @unstyled %{italic: false, underline: false, align: 2, size: 18.0, left: 0.0, right: 0.0}

  @doc """
  The script as a WebVTT file and the number of cues in it, or what could not be read.
  """
  @spec webvtt(String.t()) ::
          {:ok, %{text: String.t(), cues: non_neg_integer()}} | {:error, String.t()}
  def webvtt(script) do
    read = read(script)

    cues =
      read.events
      |> Enum.reverse()
      |> Enum.map(&cue(&1, read))
      |> Enum.reject(&(&1.lines == [] or &1.to <= &1.from))
      |> lettered(read.picture)
      |> Enum.sort_by(& &1.from)
      |> joined()
      |> Enum.reject(&(is_map_key(&1, :x) and &1.to - &1.from < @read))

    text = IO.iodata_to_binary(["WEBVTT\n" | Enum.map(cues, &written/1)])

    {:ok, %{text: text, cues: length(cues)}}
  catch
    {:unreadable, what} -> {:error, what}
  end

  # --- The script ------------------------------------------------------------------

  defp read(script) do
    script
    |> String.trim_leading("﻿")
    |> String.split(["\r\n", "\n", "\r"])
    |> Enum.reduce(
      %{section: nil, format: [], width: nil, height: nil, styles: %{}, events: []},
      &line/2
    )
    |> then(&Map.put(&1, :picture, picture(&1.width, &1.height)))
  end

  defp line("[" <> _ = heading, read),
    do: %{read | section: heading |> String.trim() |> String.downcase(), format: []}

  defp line(line, read) do
    case String.split(line, ":", parts: 2) do
      [key, value] -> entry(read.section, String.trim(key), String.trim_leading(value), read)
      _no_key -> read
    end
  end

  defp entry("[script info]", "PlayResX", value, read), do: %{read | width: extent(value)}
  defp entry("[script info]", "PlayResY", value, read), do: %{read | height: extent(value)}

  defp entry(_section, "Format", value, read),
    do: %{read | format: value |> String.split(",") |> Enum.map(&String.trim/1)}

  defp entry(section, "Style", value, read) when section in ["[v4 styles]", "[v4+ styles]"] do
    fields = fields(read.format, value)

    style = %{
      italic: set?(fields["Italic"]),
      underline: set?(fields["Underline"]),
      align: alignment(section, whole(fields["Alignment"])),
      size: number(fields["Fontsize"]),
      left: number(fields["MarginL"]),
      right: number(fields["MarginR"])
    }

    put_in(read.styles[unstarred(fields["Name"])], style)
  end

  defp entry("[events]", "Dialogue", value, read),
    do: %{read | events: [fields(read.format, value) | read.events]}

  defp entry(_section, _key, _value, read), do: read

  defp fields([], value), do: unreadable("no Format line before: #{value}")

  # The last field is the text, which may contain commas.
  defp fields(format, value),
    do: format |> Enum.zip(String.split(value, ",", parts: length(format))) |> Map.new()

  defp unstarred(nil), do: unreadable("a line with no style name")
  defp unstarred(name), do: name |> String.trim() |> String.trim_leading("*")

  # True is written as -1 or as 1.
  defp set?(value), do: value != nil and String.trim(value) not in ["0", ""]

  defp alignment("[v4 styles]", legacy), do: numpad(legacy)
  defp alignment("[v4+ styles]", align) when align in 1..9, do: align
  defp alignment(_section, align), do: unreadable("alignment #{align}")

  # Legacy alignments are 1 to 3 along the bottom, 5 to 7 along the top and 9 to 11 across
  # the middle.
  defp numpad(legacy) when legacy in 1..3, do: legacy
  defp numpad(legacy) when legacy in 5..7, do: legacy + 2
  defp numpad(legacy) when legacy in 9..11, do: legacy - 5
  defp numpad(legacy), do: unreadable("alignment #{legacy}")

  defp picture(nil, nil), do: @picture
  defp picture(width, nil), do: {width, width * 3 / 4}
  defp picture(nil, height), do: {height * 4 / 3, height}
  defp picture(width, height), do: {width, height}

  # Zero states no size.
  defp extent(value) do
    case whole(value) do
      0 -> nil
      extent when extent > 0 -> extent
      extent -> unreadable("a picture #{extent} across")
    end
  end

  defp whole(value), do: value |> number() |> trunc()

  defp number(nil), do: unreadable("a line with a number missing")

  defp number(value) do
    case value |> String.trim() |> Float.parse() do
      {number, _rest} -> number
      :error -> unreadable("#{inspect(value)} where a number should be")
    end
  end

  @spec unreadable(String.t()) :: no_return()
  defp unreadable(what), do: throw({:unreadable, what})

  # --- One line of it --------------------------------------------------------------

  defp cue(event, read) do
    style = styled(read.styles, event["Style"])

    said =
      said(event["Text"] || unreadable("a line with no text field"), %{
        style: style,
        styles: read.styles,
        italic: style.italic,
        bold: false,
        underline: style.underline,
        hidden: false,
        drawing: false,
        align: nil,
        at: nil,
        size: style.size,
        spans: []
      })

    from = clocked(event["Start"])
    to = clocked(event["End"])
    spans = Enum.map(Enum.reverse(said.spans), &text/1)
    lines = lines(spans)
    align = said.align || style.align

    case resting(said.at, to - from) do
      nil ->
        room = %{
          left: margin(event["MarginL"], style.left),
          right: margin(event["MarginR"], style.right)
        }

        %{from: from, to: to, lines: lines, settings: stacked(align, read.picture, room)}

      {x, y} ->
        %{
          from: from,
          to: to,
          lines: lines,
          x: x,
          y: top(y, align, length(lines) * said.size),
          side: Enum.at([:left, :center, :right], rem(align - 1, 3)),
          size: said.size,
          spans: spans,
          text: Enum.map_join(spans, &elem(&1, 1))
        }
    end
  end

  defp text({marks, text}), do: {marks, IO.iodata_to_binary(text)}

  # A line that moves is placed where it ends, or where it starts if it stands there for more
  # than half its time.
  defp resting([x1, y1, _x2, _y2, begins, _ends], lasts) when begins * 2 > lasts, do: {x1, y1}
  defp resting([_x1, _y1, x2, y2 | _times], _lasts), do: {x2, y2}
  defp resting([x, y | _rest], _lasts), do: {x, y}
  defp resting(nil, _lasts), do: nil

  # A style the script does not define is the one named Default.
  defp styled(styles, name),
    do: styles[unstarred(name)] || styles["Default"] || @unstyled

  # A line's margin of zero takes its style's.
  defp margin(own, style) do
    own = number(own)
    if own == 0, do: style, else: own
  end

  defp clocked(time) do
    case Regex.run(~r/^\s*(\d+):(\d+):(\d+(?:\.\d+)?)\s*$/, time || "", capture: :all_but_first) do
      [hours, minutes, seconds] ->
        (String.to_integer(hours) * 3_600 + String.to_integer(minutes) * 60) * 1_000 +
          round(number(seconds) * 1_000)

      nil ->
        unreadable("#{inspect(time)} where a time should be")
    end
  end

  # Text in braces is a run of override tags, or a comment where it holds no tag.
  defp said("", state), do: state
  defp said("\\N" <> rest, state), do: said(rest, add(state, "\n"))
  defp said("\\n" <> rest, state), do: said(rest, add(state, " "))
  defp said("\\h" <> rest, state), do: said(rest, add(state, " "))
  defp said("\\{" <> rest, state), do: said(rest, add(state, "{"))
  defp said("\\}" <> rest, state), do: said(rest, add(state, "}"))

  defp said("{" <> rest, state) do
    case String.split(rest, "}", parts: 2) do
      [block, rest] -> said(rest, block |> tags() |> Enum.reduce(state, &tagged/2))
      [_unclosed] -> said(rest, add(state, "{"))
    end
  end

  defp said(<<next::utf8, rest::binary>>, state), do: said(rest, add(state, <<next::utf8>>))

  defp add(%{drawing: true} = state, _text), do: state
  defp add(%{hidden: true} = state, _text), do: state

  defp add(state, text) do
    marks = {state.italic, state.bold, state.underline}

    case state.spans do
      [{^marks, held} | rest] -> %{state | spans: [{marks, [held, text]} | rest]}
      spans -> %{state | spans: [{marks, text} | spans]}
    end
  end

  # The tags inside `\t(…)` are the end of an animation and are not read.
  defp tags(block) do
    ~r/\\([^\\(]*(?:\((?:[^()]|\([^()]*\))*\)?)?)/
    |> Regex.scan(block, capture: :all_but_first)
    |> Enum.map(fn [tag] -> String.trim(tag) end)
  end

  defp tagged("i" <> on, state) when on in ["", "0", "1"],
    do: %{state | italic: marked(on, state.style.italic)}

  defp tagged("u" <> on, state) when on in ["", "0", "1"],
    do: %{state | underline: marked(on, state.style.underline)}

  defp tagged("b", state), do: %{state | bold: false}
  defp tagged("r", state), do: restyled(state, state.style)

  defp tagged("r" <> name, state) when is_map_key(state.styles, name),
    do: restyled(state, state.styles[name])

  defp tagged(tag, state) do
    case Regex.run(
           ~r/^(?:(b|p|an|a|fs)(\d+)|(alpha)&?H?([0-9A-Fa-f]+)&?|(pos|move)\((.*))$/,
           tag,
           capture: :all_but_first
         ) do
      nil -> state
      found -> found |> Enum.reject(&(&1 == "")) |> set(state)
    end
  end

  # `\b` takes 0, 1 or a weight from 100.
  defp set(["b", weight], state),
    do: %{state | bold: weight == "1" or String.to_integer(weight) > 500}

  defp set(["p", scale], state), do: %{state | drawing: scale != "0"}
  defp set(["fs", size], state), do: %{state | size: number(size)}
  defp set(["alpha", alpha], state), do: %{state | hidden: String.upcase(alpha) == "FF"}

  # The first placement in a line wins.
  defp set([kind, place], %{align: nil} = state) when kind in ["an", "a"] do
    case {kind, String.to_integer(place)} do
      {"an", place} when place in 1..9 -> %{state | align: place}
      {"a", place} when place in [1, 2, 3, 5, 6, 7, 9, 10, 11] -> %{state | align: numpad(place)}
      _no_such_place -> state
    end
  end

  defp set([kind, at], %{at: nil} = state) when kind in ["pos", "move"] do
    case Regex.scan(~r/-?\d+(?:\.\d+)?/, at) do
      [_x, _y | _rest] = numbers -> %{state | at: Enum.map(numbers, fn [n] -> number(n) end)}
      _no_point -> state
    end
  end

  defp set(_tag, state), do: state

  defp marked("", styled), do: styled
  defp marked(on, _styled), do: on == "1"

  defp restyled(state, style) do
    %{
      state
      | italic: style.italic,
        bold: false,
        underline: style.underline,
        hidden: false,
        size: style.size
    }
  end

  # --- The cue ---------------------------------------------------------------------

  # The lines at a point of their own, those typeset in pieces joined. A cue of several
  # lines is no piece of one.
  defp lettered(cues, picture) do
    {stacked, placed} = Enum.split_with(cues, &is_map_key(&1, :settings))
    {pieces, blocks} = Enum.split_with(placed, &match?([_only], &1.lines))

    lines =
      for piece <- Lettering.lines(pieces),
          do: %{piece | lines: piece.spans |> merged() |> lines()}

    stacked ++ Enum.map(lines ++ blocks, &Map.put(&1, :settings, pointed(&1, picture)))
  end

  # Neighbouring text with the same marks as one run of it.
  defp merged(spans) do
    spans
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map(fn [{marks, _text} | _rest] = run ->
      {marks, Enum.map_join(run, &elem(&1, 1))}
    end)
  end

  # A blank line ends a WebVTT cue, so blank lines are dropped.
  defp lines(spans) do
    spans
    |> Enum.flat_map(fn {marks, text} ->
      text
      |> String.split("\n")
      |> Enum.map(&{marks, &1})
      |> Enum.intersperse(:break)
    end)
    |> Enum.chunk_by(&(&1 == :break))
    |> Enum.reject(&blank?/1)
    |> Enum.map(fn line -> Enum.map_join(line, &marked_up/1) end)
  end

  defp blank?([:break | _more]), do: true
  defp blank?(line), do: Enum.all?(line, fn {_marks, text} -> String.trim(text) == "" end)

  defp marked_up({_marks, ""}), do: ""

  defp marked_up({{italic, bold, underline}, text}) do
    for {true, tag} <- [{underline, "u"}, {bold, "b"}, {italic, "i"}], reduce: escaped(text) do
      held -> "<#{tag}>#{held}</#{tag}>"
    end
  end

  defp escaped(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # A line with no point of its own is stacked by the player: at the bottom, or at the top
  # with `line:0`.
  defp stacked(align, {width, _height}, room) do
    along =
      case rem(align - 1, 3) do
        0 -> ["position:#{percent(room.left, width)}", "align:left"]
        1 -> []
        2 -> ["position:#{percent(width - room.right, width)}", "align:right"]
      end

    case div(align - 1, 3) do
      0 -> along
      1 -> ["line:50%" | along]
      2 -> ["line:0" | along]
    end
  end

  # WebVTT places a cue by its top edge, so a line aligned to its bottom or middle is raised
  # by its height.
  defp top(y, align, height) do
    case div(align - 1, 3) do
      0 -> y - height
      1 -> y - height / 2
      2 -> y
    end
  end

  defp pointed(%{x: x, y: y, side: side}, {width, height}),
    do: ["line:#{percent(y, height)}", "position:#{percent(x, width)}", "align:#{side}"]

  defp percent(part, whole) do
    of = (part / whole * 100) |> max(0.0) |> min(100.0)
    :erlang.float_to_binary(of, [:compact, decimals: 2]) <> "%"
  end

  # Takes the cues in order of when each begins.
  defp joined(cues) do
    {held, _last} = Enum.reduce(cues, {%{}, %{}}, &join/2)

    held |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
  end

  # `held` is each cue kept, by its place in the file, and `last` the place of the latest
  # cue with each text.
  defp join(cue, {held, last}) do
    at = last[cue.lines]

    if at != nil and cue.from <= held[at].to do
      {update_in(held[at].to, &max(&1, cue.to)), last}
    else
      {Map.put(held, map_size(held), cue), Map.put(last, cue.lines, map_size(held))}
    end
  end

  defp written(cue) do
    timing = Enum.join(["#{clock(cue.from)} --> #{clock(cue.to)}" | cue.settings], " ")
    ["\n", timing, "\n", Enum.intersperse(cue.lines, "\n"), "\n"]
  end

  defp clock(milliseconds) do
    seconds = div(milliseconds, 1_000)

    [div(seconds, 3_600), rem(div(seconds, 60), 60), rem(seconds, 60)]
    |> Enum.map_join(":", &padded(&1, 2))
    |> Kernel.<>("." <> padded(rem(milliseconds, 1_000), 3))
  end

  defp padded(number, width), do: number |> Integer.to_string() |> String.pad_leading(width, "0")
end
