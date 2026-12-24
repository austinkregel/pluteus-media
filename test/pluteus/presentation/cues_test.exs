defmodule Pluteus.Presentation.CuesTest do
  @moduledoc "A subtitle script, converted to WebVTT."

  use ExUnit.Case, async: true

  alias Pluteus.Presentation.{Cues, Registry}

  @styles """
  [Script Info]
  PlayResX: 1000
  PlayResY: 500

  [V4+ Styles]
  Format: Name, Fontname, Fontsize, PrimaryColour, Bold, Italic, Underline, Alignment, MarginL, MarginR, MarginV
  Style: Default,Arial,50,&H00FFFFFF,-1,0,0,2,10,10,10
  Style: Thought,Arial,50,&H00FFFFFF,0,-1,0,2,10,10,10
  Style: Sign,Arial,50,&H00FFFFFF,0,0,0,8,10,10,10
  Style: Aside,Arial,50,&H00FFFFFF,0,0,0,1,100,10,10

  [Events]
  Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
  """

  defp script(lines), do: @styles <> Enum.map_join(lines, "\n", &dialogue/1)

  defp dialogue({style, text}), do: dialogue({style, "0:00:01.00", "0:00:02.50", text})

  defp dialogue({style, from, to, text}),
    do: "Dialogue: 0,#{from},#{to},#{style},,0,0,0,,#{text}"

  defp cues(lines) do
    {:ok, %{text: "WEBVTT\n" <> rest, cues: count}} = Cues.webvtt(script(lines))

    cues =
      for block <- String.split(rest, "\n\n"), block = String.trim(block, "\n"), block != "" do
        [timing, text] = String.split(block, "\n", parts: 2)
        {timing, text}
      end

    assert length(cues) == count
    cues
  end

  defp text(style \\ "Default", line) do
    [{_timing, text}] = cues([{style, line}])
    text
  end

  defp placed(style \\ "Default", line) do
    [{"00:00:01.000 --> 00:00:02.500" <> settings, _text}] = cues([{style, line}])
    String.trim(settings)
  end

  test "spec-10 §11.5 a line is a cue with its times and its text" do
    assert cues([{"Default", "0:59:59.99", "1:00:02.00", "Hello, there"}]) ==
             [{"00:59:59.990 --> 01:00:02.000", "Hello, there"}]
  end

  test "a script with nothing said is a file with no cues" do
    assert Cues.webvtt(@styles) == {:ok, %{text: "WEBVTT\n", cues: 0}}
  end

  describe "the text" do
    test "breaks, hard spaces and literal braces are kept" do
      assert text("One\\NTwo") == "One\nTwo"
      assert text("One\\nTwo") == "One Two"
      assert text("One\\hTwo") == "One Two"
      assert text("\\{sic\\}") == "{sic}"
      assert text("{unclosed") == "{unclosed"
    end

    test "a blank line is dropped" do
      assert text("One\\N\\N Two\\N ") == "One\n Two"
    end

    test "characters WebVTT reads as markup are escaped" do
      assert text("a < b & c > d") == "a &lt; b &amp; c &gt; d"
    end

    test "italic, bold and underline are kept, within a line and from its style" do
      assert text("{\\i1}No{\\i0} way") == "<i>No</i> way"
      assert text("{\\b1}No{\\b} {\\u1}way") == "<b>No</b> <u>way</u>"
      assert text("Thought", "Hm") == "<i>Hm</i>"
      assert text("Thought", "Hm {\\i0}aloud{\\i}…") == "<i>Hm </i>aloud<i>…</i>"
      assert text("{\\rThought}Hm{\\r} aloud") == "<i>Hm</i> aloud"
    end

    test "each line of a marked run is marked by itself" do
      assert text("{\\i1}One\\NTwo") == "<i>One</i>\n<i>Two</i>"
    end

    test "a style's own bold, and faces, sizes and colours, are dropped" do
      assert text("{\\fnArial\\fs90\\c&H0000FF&}Loud") == "Loud"
    end

    test "drawings, hidden text and comments are dropped" do
      assert cues([{"Default", "{\\p1}m 0 0 l 100 0 100 100{\\p0}"}]) == []
      assert cues([{"Default", "{\\alpha&HFF&}unseen"}]) == []
      assert text("{check this}Said") == "Said"
      assert text("{\\alpha&HFF&}un{\\alpha&H00&}seen") == "seen"
    end
  end

  describe "the place" do
    test "a line at the bottom centre states none" do
      assert placed("Said") == ""
    end

    test "a line at the top is on the first line" do
      assert placed("Sign", "Station") == "line:0"
      assert placed("{\\an8}Station") == "line:0"
      assert placed("{\\a6}Station") == "line:0"
    end

    test "a line at a side is in by its margin" do
      assert placed("Aside", "Said") == "position:10.0% align:left"
      assert placed("{\\an6}Said") == "line:50% position:99.0% align:right"
    end

    test "a line at a point is placed by its top edge" do
      assert placed("{\\an8\\pos(250,100)}Station") == "line:20.0% position:25.0% align:center"
      assert placed("{\\pos(250,100)}Station") == "line:10.0% position:25.0% align:center"
      assert placed("{\\an4\\pos(250,100)}A\\NB") == "line:10.0% position:25.0% align:left"
    end

    test "a line that moves is placed where it ends" do
      ends = "line:90.0% position:90.0% align:left"

      assert placed("{\\an7\\move(100,50,900,450)}Car") == ends
      assert placed("{\\an7\\move(100,50,900,450,0,400)}Car") == ends
      assert placed("{\\an7\\move(100,50,900,450,700,1400)}Car") == ends
    end

    test "a line that stands for more than half its time before it moves is placed there" do
      assert placed("{\\an7\\move(100,50,900,450,1200,1500)}Car") ==
               "line:10.0% position:10.0% align:left"
    end

    test "a point outside the picture is at its edge" do
      assert placed("{\\an7\\pos(-40,900)}Car") == "line:100.0% position:0.0% align:left"
    end

    test "the first placement in a line wins" do
      assert placed("{\\an8}{\\an2}Station") == "line:0"
    end

    test "an animation's tags do not place it" do
      assert placed("{\\t(0,500,\\an8\\fs90)}Said") == ""
    end
  end

  describe "repeats" do
    test "a line drawn in several layers is one cue" do
      sign = {"Sign", "{\\pos(100,100)}Station"}
      assert [_one] = cues([sign, sign, sign])
    end

    test "a line redrawn each frame is one cue where it was first put" do
      assert [{timing, "Station"}] =
               cues([
                 {"Sign", "0:00:01.00", "0:00:01.08", "{\\pos(100,100)}Station"},
                 {"Sign", "0:00:01.08", "0:00:01.16", "{\\pos(110,100)}Station"},
                 {"Sign", "0:00:01.16", "0:00:01.24", "{\\pos(120,100)}Station"}
               ])

      assert timing == "00:00:01.000 --> 00:00:01.240 line:20.0% position:10.0% align:center"
    end

    test "text at a point showing for under a fifth of a second is dropped" do
      assert cues([{"Sign", "0:00:01.00", "0:00:01.19", "{\\pos(100,100)}Station"}]) == []
      assert [_one] = cues([{"Sign", "0:00:01.00", "0:00:01.20", "{\\pos(100,100)}Station"}])
      assert [_one] = cues([{"Default", "0:00:01.00", "0:00:01.10", "No."}])
    end

    test "a line said again later is another cue" do
      assert [_first, _second] =
               cues([
                 {"Default", "0:00:01.00", "0:00:02.00", "No."},
                 {"Default", "0:00:03.00", "0:00:04.00", "No."}
               ])
    end

    test "different lines at once are cues of their own, in order of when each begins" do
      assert [{_, "First"}, {_, "Second"}] =
               cues([
                 {"Default", "0:00:02.00", "0:00:04.00", "Second"},
                 {"Default", "0:00:01.00", "0:00:04.00", "First"}
               ])
    end
  end

  describe "a line typeset in pieces" do
    test "is one cue about its middle, with its spaces" do
      assert [{timing, "I'll carry on"}] = cues(typeset(letters("I'll carry on")))

      assert timing =~
               ~r/^00:00:01.000 --> 00:00:02.500 line:20.0% position:\d+.\d+% align:center$/

      assert [{_, "Risk everything on the present"}] =
               cues(typeset(["Risk", " every", "thing", " on", " the", " present"]))

      assert [{_, "kono subete ima"}] =
               cues(typeset(["ko", "no", " su", "be", "te", " i", "ma"]))
    end

    test "is whole where its face is narrow" do
      assert [{_, "I'll carry on"}] = cues(typeset(letters("I'll carry on"), type: 25))
    end

    test "keeps a word said twice" do
      assert [{_, "Cry Out! Cry Out! sono shi wo"}] =
               cues(typeset(["Cry", " Out!", " Cry", " Out!", " so", "no", " shi", " wo"]))
    end

    test "has no spaces where its gaps are all alike" do
      assert [{_, "CryOut!"}] = cues(typeset(["Cry", " Out!"]))
      assert [{_, "party"}] = cues(typeset(["par", "ty"]))
    end

    test "is one cue however many layers and frames it is drawn in" do
      line = letters("carry on")

      assert [{_, "carry on"}] = cues(typeset(line) ++ typeset(line) ++ typeset(["carry", " on"]))

      assert [{timing, "carry on"}] =
               cues(
                 typeset(line, from: 1.0, to: 1.2) ++
                   typeset(line, from: 1.2, to: 1.4, x: 105) ++
                   typeset(line, from: 1.4, to: 1.6, x: 110)
               )

      assert timing =~ "00:00:01.000 --> 00:00:01.600"
    end

    test "shows from its first piece to its last" do
      staggered =
        for {{style, _from, _to, text}, at} <- Enum.with_index(typeset(letters("carry"))),
            do: {style, "0:00:01.#{at}0", "0:00:02.#{at}0", text}

      assert [{"00:00:01.000 --> 00:00:02.400" <> _place, "carry"}] = cues(staggered)
    end

    test "is not said again by its own letters as they leave" do
      leaving = {"Sign", "0:00:01.50", "0:00:02.00", "{\\pos(140,130)}arr"}

      assert [{_, "carry on"}] = cues(typeset(letters("carry on")) ++ [leaving])
    end

    test "keeps its marks" do
      assert [{_, "<i>ca</i>r"}] =
               cues(typeset(["{\\i1}c", "{\\i1}a", "r"]))
    end

    test "is apart from a line on another row, and from one further along" do
      assert [{_, "here"}, {_, "there"}] =
               cues(typeset(letters("here")) ++ typeset(letters("there"), y: 200))

      assert [{_, "here"}, {_, "there"}] =
               cues(typeset(letters("here")) ++ typeset(letters("there"), x: 400))
    end
  end

  defp letters(line), do: Regex.scan(~r/ ?[^ ]/, line) |> List.flatten()

  defp typeset(pieces, as \\ []) do
    as = Keyword.merge([x: 100, y: 100, from: 1.0, to: 2.5, type: 40], as)

    {lines, _x} =
      Enum.map_reduce(pieces, as[:x], fn piece, x ->
        text = String.trim_leading(piece)
        left = x + width(String.replace_suffix(piece, text, "")) * as[:type]
        across = text |> String.replace(~r/{.*}/, "") |> width() |> Kernel.*(as[:type])

        {{"Sign", clock(as[:from]), clock(as[:to]),
          "{\\pos(#{round(left + across / 2)},#{as[:y]})}#{text}"}, left + across}
      end)

    lines
  end

  defp width(text) do
    %{letters: letters} = Registry.letter_widths()
    text |> String.graphemes() |> Enum.map(&Map.fetch!(letters, &1)) |> Enum.sum()
  end

  defp clock(seconds), do: "0:00:0" <> :erlang.float_to_binary(seconds, decimals: 2)

  test "the older styles are read, whose alignments are numbered differently" do
    script = """
    [Script Info]
    PlayResX: 1000
    PlayResY: 500

    [V4 Styles]
    Format: Name, Fontname, Fontsize, Bold, Italic, Alignment, MarginL, MarginR, MarginV
    Style: *Default,Arial,50,0,0,6,10,10,10

    [Events]
    Format: Marked, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: Marked=0,0:00:01.00,0:00:02.00,*Default,,0000,0000,0000,,Station
    """

    assert {:ok, %{text: text}} = Cues.webvtt(script)
    assert text =~ "00:00:01.000 --> 00:00:02.000 line:0\nStation"
  end

  describe "what cannot be read is recorded as fields, with the line it is on" do
    test "a time that is not one" do
      assert Cues.webvtt(script([{"Default", "soon", "0:00:02.00", "Said"}])) ==
               {:error, %{"not_a_time" => "soon", "line" => 14}}
    end

    test "a line with fields missing" do
      assert Cues.webvtt(@styles <> "Dialogue: 0,0:00:01.00,0:00:02.00,Default") ==
               {:error, %{"missing" => "text", "line" => 14}}
    end

    test "events with no format" do
      assert Cues.webvtt("[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Said") ==
               {:error, %{"missing" => "format", "line" => 2}}
    end

    test "a style with an alignment that is not one" do
      styles = "[V4+ Styles]\nFormat: Name, Fontsize, Alignment, MarginL, MarginR\n"

      assert Cues.webvtt(styles <> "Style: Default,50,12,10,10") ==
               {:error, %{"alignment" => 12, "line" => 3}}
    end

    test "every field recorded is one the findings registry labels" do
      listed = Enum.flat_map(Pluteus.Registry.read("findings")["detail"], & &1["keys"])

      for script <- [
            script([{"Default", "soon", "0:00:02.00", "Said"}]),
            script([{"Default", "0:00:01.00", nil, "Said"}]),
            @styles <> "Dialogue: 0,0:00:01.00,0:00:02.00,Default",
            "[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Said",
            "[Script Info]\nPlayResX: -5",
            "[Script Info]\nPlayResX: wide"
          ] do
        assert {:error, fields} = Cues.webvtt(script)
        assert Map.keys(fields) -- listed == [], inspect(fields)
      end
    end
  end
end
