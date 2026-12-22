defmodule Pluteus.Design.GlyphsTest do
  @moduledoc "The glyph constructions, checked from coordinates: radii on the grid, drawings inside their boxes, and the hard separators."

  use ExUnit.Case, async: true

  alias Pluteus.Design.Glyph
  alias Pluteus.Design.Glyphs

  @grids [24, 20, 16]

  describe "A.8.4. Radii sit on the grid, and nothing else can reach a path" do
    test "a radius off the grid is snapped to it" do
      assert Glyph.snap(2.2, 24) == 2.25
      assert Glyph.snap(1.9, 24) == 1.875
      assert Glyph.snap(0.4, 24) == 0.375
      assert Glyph.snap(1.2, 20) == 1.25
      assert Glyph.snap(0.6, 16) == 0.5
    end

    test "every corner radius in a drawing is a multiple of its grid's atom" do
      for name <- Glyphs.names(),
          box <- @grids,
          {part, drawings} <- Glyphs.parts(name, box),
          data <- drawings,
          radius <- radii(data) do
        atom = Glyph.atom(box)

        assert_in_delta Float.round(radius / atom) * atom,
                        radius,
                        0.0001,
                        "#{name}'s #{part} at #{box} has a radius of #{radius}, " <>
                          "off the #{atom} grid"
      end
    end

    test "a dot is a zero-length segment and no drawing uses a circle element" do
      assert Glyph.dot(4, 4) == "M4 4h.008v.008h-.008Z"

      for name <- Glyphs.names(), box <- @grids do
        refute Glyphs.paths(name, box) =~ "<circle"
      end
    end

    test "an arc beyond half a turn sets the large-arc flag" do
      assert Glyph.wave(12, 12, 6, 1.5, 0.7854, 5.4978) =~ ~r/A[\d.]+ [\d.]+ 0 1 /
      refute Glyph.wave(12, 12, 6, 1.5, -0.5, 0.5) =~ ~r/A[\d.]+ [\d.]+ 0 1 /

      assert Glyph.wave(12, 12, 6, 1.5, 0.7854, 5.4978, reverse: true) =~
               ~r/A[\d.]+ [\d.]+ 0 1 /
    end

    test "every forward shape winds the same way" do
      shapes = [
        Glyph.rect(4, 4, 12, 8, 1.5, 24),
        Glyph.circle(12, 12, 6, 24),
        Glyph.bar(4, 12, 20, 12, 3, 24),
        Glyph.bar(12, 4, 12, 20, 3, 24),
        Glyph.bar(6, 18, 18, 6, 3, 24),
        Glyph.polygon([{12, 4, 1.125}, {20, 20, 0.75}, {4, 20, 0.75}], 24)
      ]

      windings = Enum.map(shapes, &winding/1)

      assert Enum.uniq(windings) == [:clockwise], "wound both ways: #{inspect(windings)}"
    end

    test "a bar closes its own terminals, whichever way it runs" do
      for {x2, y2} <- [{12, 4}, {4, 12}, {12, 12}] do
        path = Glyph.bar(4, 4, x2, y2, 1.5, 24)

        assert String.ends_with?(path, "Z")
        assert path =~ "A"
      end
    end

    test "a polygon opens on its first arc, not on a zero-length line" do
      path = Glyph.plus(12, 12, 3, 1, 24)

      refute path =~ ~r/^M([\d.]+) ([\d.]+)L\1 \2/
      assert path =~ ~r/^M[\d.]+ [\d.]+A/
    end
  end

  describe "A.8.1 and A.8.5. Three grids, each stating its own geometry" do
    test "every glyph is drawn at all three grids" do
      for name <- Glyphs.names(), box <- @grids do
        assert Glyphs.paths(name, box) =~ ~r/<path[^>]* d="/
      end
    end

    test "the outline grid carries the round cap a dot needs" do
      assert Glyphs.paths("integrity-overdue", 24) =~ ~s(stroke-linecap="round")
      assert Glyphs.paths("integrity-overdue", 24) =~ "h.008v.008h-.008Z"
    end

    test "a drawing stays inside its own box" do
      for name <- Glyphs.names(), box <- @grids, {part, drawings} <- Glyphs.parts(name, box) do
        points = Enum.flat_map(drawings, &endpoints/1)
        {low, high} = Enum.min_max(Enum.flat_map(points, &Tuple.to_list/1))

        assert low >= 0, "#{name}'s #{part} at #{box} reaches #{low}, outside its box"
        assert high <= box, "#{name}'s #{part} at #{box} reaches #{high}, outside its box"
      end
    end

    test "no grid is a scaled copy of another" do
      for name <- Glyphs.names() do
        shapes = Enum.map(@grids, fn box -> Glyphs.paths(name, box) end)

        assert Enum.uniq(shapes) == shapes, "#{name} repeats a drawing across grids"
      end
    end

    test "the disk drops its groove at 16 rather than shrinking it" do
      assert Keyword.has_key?(Glyphs.parts("music-recording", 24), :groove)
      refute Keyword.has_key?(Glyphs.parts("music-recording", 16), :groove)

      assert concentric("music-recording", 24) == 3
      assert concentric("music-recording", 20) == 4
      assert concentric("music-recording", 16) == 2
    end
  end

  describe "A.8.6. The separator each hard pair rests on" do
    test "the scanner bar crosses beyond the sheet at every grid" do
      for box <- @grids do
        parts = Glyphs.parts("scan", box)

        {sheet_left, sheet_right} = span(parts[:sheet], :x)
        {bar_left, bar_right} = span(parts[:bar], :x)

        assert bar_left < sheet_left,
               "at #{box} the bar starts at #{bar_left}, inside the sheet's #{sheet_left}"

        assert bar_right > sheet_right,
               "at #{box} the bar ends at #{bar_right}, inside the sheet's #{sheet_right}"
      end
    end

    test "the sound arc rises clear of the book's outer edge at every grid" do
      for box <- @grids do
        parts = Glyphs.parts("audiobook", box)
        {_left, book_right} = span(parts[:book], :x)

        for arc <- parts[:arcs] do
          {arc_left, _right} = span([arc], :x)

          assert arc_left > book_right,
                 "at #{box} an arc starts at #{arc_left}, over the book's edge at #{book_right}"
        end
      end
    end

    test "the music video's screen stands on nothing" do
      for {box, bottom} <- [{24, 20.25}, {20, 17}, {16, 14}] do
        lowest =
          for {_part, shapes} <- Glyphs.parts("music-video", box),
              shape <- shapes,
              {_x, y} <- endpoints(shape),
              do: y

        assert Enum.max(lowest) == bottom,
               "at #{box} something is drawn at #{Enum.max(lowest)}, below the screen"
      end
    end

    test "the music video's disk keeps an open hole that grows as a share of the box" do
      assert [hole] = Glyphs.parts("music-video", 24)[:hole]
      assert radii(hole) |> Enum.uniq() == [1.5]

      shares =
        for box <- [20, 16] do
          [screen] = Glyphs.parts("music-video", box)[:screen]
          subpaths = Regex.split(~r/(?=M)/, screen, trim: true)
          smallest = subpaths |> Enum.flat_map(&radii/1) |> Enum.min()
          [hole] = Enum.filter(subpaths, &(Enum.uniq(radii(&1)) == [smallest]))

          assert winding(hole) == :counter_clockwise, "at #{box} the hole is filled in"
          smallest / box
        end

      assert Enum.sort([1.5 / 24 | shares]) == [1.5 / 24 | shares],
             "the hole shrinks as a share of the box: #{inspect([1.5 / 24 | shares])}"
    end

    test "the arcs reduce in count at 16, where the pages become one region" do
      assert [_outer, _inner] = Glyphs.parts("audiobook", 24)[:arcs]
      assert [_outer, _inner] = Glyphs.parts("audiobook", 20)[:arcs]
      assert [_only] = Glyphs.parts("audiobook", 16)[:arcs]
    end
  end

    defp winding(data) do
    points = data |> endpoints() |> Enum.uniq()

    if Enum.count_until(points, 3) < 3 do
      [[sweep] | _rest] =
        Regex.scan(~r/A[\d.]+ [\d.]+ 0 [01] ([01])/, data, capture: :all_but_first)

      if sweep == "1", do: :clockwise, else: :counter_clockwise
    else
      ordered = Enum.reverse(points)

      area =
        ordered
        |> Enum.zip(tl(ordered) ++ [hd(ordered)])
        |> Enum.map(fn {{x1, y1}, {x2, y2}} -> x1 * y2 - x2 * y1 end)
        |> Enum.sum()

      if area > 0, do: :clockwise, else: :counter_clockwise
    end
  end

  defp span(drawings, :x) do
    drawings |> Enum.flat_map(&endpoints/1) |> Enum.map(&elem(&1, 0)) |> Enum.min_max()
  end

  defp concentric(name, box) do
    for {_part, drawings} <- Glyphs.parts(name, box), data <- drawings, radius <- radii(data) do
      radius
    end
    |> Enum.uniq()
    |> length()
  end

  defp endpoints(data) do
    data
    |> tokens()
    |> Enum.reduce({[], {0.0, 0.0}}, fn
      {"M", [x, y]}, {found, _at} ->
        {[{x, y} | found], {x, y}}

      {"L", [x, y]}, {found, _at} ->
        {[{x, y} | found], {x, y}}

      {"A", args}, {found, _at} ->
        point = Enum.take(args, -2) |> List.to_tuple()
        {[point | found], point}

      {"h", [dx]}, {found, {x, y}} ->
        {[{x + dx, y} | found], {x + dx, y}}

      {"v", [dy]}, {found, {x, y}} ->
        {[{x, y + dy} | found], {x, y + dy}}

      {"Z", []}, state ->
        state
    end)
    |> elem(0)
  end

  defp radii(data) do
    for {"A", [rx, _ry | _rest]} <- tokens(data), do: rx
  end

  defp tokens(data) do
    Regex.scan(~r/([MLAZhv])([^MLAZhv]*)/, data, capture: :all_but_first)
    |> Enum.map(fn [command, args] -> {command, numbers(args)} end)
  end

  defp numbers(text) do
    Regex.scan(~r/-?(?:\d+\.\d+|\d+|\.\d+)/, text)
    |> List.flatten()
    |> Enum.map(fn token ->
      token |> String.replace(~r/^(-?)\./, "\\g{1}0.") |> Float.parse() |> elem(0)
    end)
  end
end
