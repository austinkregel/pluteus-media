defmodule PluteusWeb.IconTest do
  @moduledoc """
  Annex A.8's size ladder and the licence obligation of A.8.1.

  Forced colours override `background-color`, so a masked element draws nothing, and
  nothing reports it (A.8.1). The test checks the mechanism: `currentColor`, the viewBox
  for each grid, and one drawing per band.
  """

  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Pluteus.Design.Glyphs
  alias Pluteus.Design.Icons
  alias PluteusWeb.Icon

  describe "A.8.1. Inline vectors taking their colour from the text colour" do
    test "a glyph is an svg and never a masked background" do
      html = render("hero-play-mini")

      assert html =~ "<svg"
      assert html =~ ~s(fill="currentColor")
      refute html =~ "background-color"
      refute html =~ "mask"
    end

    test "the 24 outline is stroked with currentColor at A.8.1's own width" do
      html = render("hero-play")

      assert html =~ ~s(fill="none")
      assert html =~ ~s(stroke="currentColor")
      assert html =~ ~s(stroke-width="1.5")
    end

    test "a glyph is hidden from assistive technology, so its label is its control's" do
      # A glyph is hidden from assistive technology. Its control carries the label.
      assert render("hero-x-mark-mini") =~ ~s(aria-hidden="true")
    end

    test "the licence and the permission notice travel with the copies" do
      # A.8.1 requires the copyright and permission notice to travel with the vendored
      # copies and with any glyph derived from them. The LICENSE file sits outside the
      # `optimized` tree the drawings come from.
      licence = File.read!(Path.join(Icons.root(), "LICENSE"))

      assert licence =~ "MIT License"
      assert licence =~ "Copyright (c) Tailwind Labs, Inc."
      assert licence =~ "The above copyright notice and this permission notice shall be included"
    end
  end

  describe "A.8.2. One variant per size band" do
    test "the drawing's own grid decides the rendered size" do
      assert render("hero-arrow-path-micro") =~ ~s(viewBox="0 0 16 16")
      assert render("hero-arrow-path-micro") =~ "size-4"

      assert render("hero-arrow-path-mini") =~ ~s(viewBox="0 0 20 20")
      assert render("hero-arrow-path-mini") =~ "size-5"

      assert render("hero-arrow-path") =~ ~s(viewBox="0 0 24 24")
      assert render("hero-arrow-path") =~ "size-6"
    end

    test "each grid is a separate drawing, not the same one three times" do
      # Each size band is a separate drawing (A.8.1).
      drawings =
        ["hero-play-micro", "hero-play-mini", "hero-play"]
        |> Enum.map(&render/1)
        |> Enum.map(fn html -> html |> String.split(~s(d=")) |> Enum.at(1) end)

      assert Enum.uniq(drawings) == drawings
    end

    test "A.8.2's television figures come from the 24 outline, and only from it" do
      assert render("hero-play", 80) =~ "size-20"
      assert render("hero-play", 96) =~ "size-24"

      assert_raise ArgumentError, fn -> render("hero-play-mini", 96) end
      assert_raise ArgumentError, fn -> render("hero-play-micro", 80) end
    end

    test "every glyph is vendored at all three bands" do
      # Every glyph is vendored at all three bands, so each band is available.
      for glyph <- Icons.inventory(), suffix <- Map.keys(Icons.bands()) do
        assert "hero-#{glyph}#{suffix}" in Icon.names()
      end
    end
  end

  describe "A.9.5. The vocabulary is enumerated, and a name outside it raises" do
    test "the vocabulary on disk is exactly the one declared" do
      # The vendor task compiles the app before it fetches the files, so the names come
      # from the files on disk. This assertion compares them with the declaration.
      declared =
        for glyph <- Icons.inventory(), suffix <- Map.keys(Icons.bands()) do
          "hero-#{glyph}#{suffix}"
        end

      drawn = Enum.map(Icons.drawn(), fn {name, _glyph, _box} -> name end)

      assert Enum.sort(declared ++ drawn) == Icon.names()

      for {name, path, _grid} <- Icons.drawings() do
        assert File.exists?(path), "#{name} is declared and #{path} is not on disk"
      end
    end

    test "a drawn glyph is in the vocabulary at all three grids, with no vendored prefix" do
      # The household's own glyphs carry no `hero-` prefix. The vendored ones do.
      for glyph <- Glyphs.names(), suffix <- Map.keys(Icons.bands()) do
        name = "#{glyph}#{suffix}"

        assert name in Icon.names()
        refute String.starts_with?(name, "hero-")
      end
    end

    test "a name the set does not carry raises rather than rendering nothing" do
      # A name is a key into the vendored set, so a misspelling raises.
      assert_raise KeyError, fn -> render("hero-plaay-mini") end
      assert_raise KeyError, fn -> render("hero-play-solid") end
    end

    test "every glyph the interface names is one the set carries" do
      # Reads the glyph names from the templates.
      named =
        Path.join(File.cwd!(), "lib/pluteus_web/**/*.{ex,heex}")
        |> Path.wildcard()
        |> Enum.flat_map(fn file ->
          Regex.scan(~r/"(hero-[a-z0-9-]+)"/, File.read!(file), capture: :all_but_first)
        end)
        |> List.flatten()
        |> Enum.uniq()

      assert named != [], "no glyph was found in the source, so this asserts nothing"

      for name <- named do
        assert name in Icon.names(), "#{name} is named in a template and is not vendored"
      end
    end
  end

  describe "A.8.9. A glyph that points along the line turns with it" do
    test "the traversal pair is drawn mirrored in a right-to-left document, in every band" do
      for glyph <- ~w(chevron-left chevron-right), suffix <- Map.keys(Icons.bands()) do
        assert render("hero-#{glyph}#{suffix}") =~ "rtl:-scale-x-100"
      end
    end

    test "a glyph pointing along time, in a circle or up and down is not" do
      for name <- ~w(next-mini previous-mini forward-30-mini back-10-mini hero-play-mini
                     hero-arrow-path-mini hero-bars-arrow-down-mini hero-chevron-up-down-mini) do
        refute render(name) =~ "rtl:", "#{name} turned round with the words"
      end
    end

    test "every glyph declared as mirrored is one the set carries" do
      for glyph <- Icons.mirrored() do
        assert glyph in Icons.inventory(), "#{glyph} is mirrored and not vendored"
      end
    end
  end

  defp render(name, size \\ nil) do
    %{name: name, size: size, class: nil, __changed__: nil}
    |> Icon.icon()
    |> rendered_to_string()
  end
end
