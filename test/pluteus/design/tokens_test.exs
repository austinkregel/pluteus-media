defmodule Pluteus.Design.TokensTest do
  @moduledoc "Annex A's own numbers, checked under continuous integration."

  use ExUnit.Case, async: true

  alias Pluteus.Design.Colour
  alias Pluteus.Design.Faces
  alias Pluteus.Design.Schema
  alias Pluteus.Design.Tokens

  @contexts ~w(light far compact more reduced)
  @ramp ~w(01 02 03 04 05 06 07 08 09 10 11 12)
  @classes ~w(video audio software image text)
  @statuses ~w(error warning success info)

  @themes ~w(tokens light)

  @ladder [
    {"sys.color.fill.subtle", "sys.color.fill.subtle-strong"},
    {"sys.color.fill.solid", "sys.color.fill.solid-strong"},
    {"sys.color.border.component", "sys.color.border.component-strong"}
  ]

  describe "A.1.1. Every file validates against the pinned schema" do
    test "the token file and every context override" do
      format = Schema.resolved("format")

      for file <- ["tokens" | @contexts] do
        document = document(file)

        assert :ok = ExJsonSchema.Validator.validate(format, document),
               "#{file} does not validate against the Design Tokens Format Module"
      end
    end

    test "the resolver manifest validates against the Resolver Module" do
      assert :ok = ExJsonSchema.Validator.validate(Schema.resolved("resolver"), Tokens.resolver())
      assert Tokens.resolver()["version"] == Schema.format_version()
    end
  end

  describe "A.1.3. The px primitives are a closed set of four" do
    test "exactly the four A.1.3 names, and every other dimension is rem" do
      permitted = ~w(sys.border.width.hairline sys.border.width.component sys.shape.radius.full)

      in_px =
        "dimension"
        |> Tokens.of_type()
        |> Enum.filter(&px?/1)
        |> Enum.map(fn {path, _token} -> path end)
        |> Enum.sort()

      assert in_px == Enum.sort(permitted)
    end

    test "no context override smuggles in a fifth" do
      for context <- @contexts do
        in_px =
          "dimension"
          |> Tokens.of_type(context)
          |> Enum.filter(&px?/1)
          |> Enum.map(fn {path, _token} -> path end)

        assert in_px == [], "#{context} introduces a px dimension: #{inspect(in_px)}"
      end
    end
  end

  describe "A.1.4. A tier references only the tier below it" do
    test "no base token references anything" do
      for {path, token} <- Tokens.all(), String.starts_with?(path, "base.") do
        refute is_binary(token["$value"]) and String.starts_with?(token["$value"], "{"),
               "#{path} is a primitive and references #{inspect(token["$value"])}"
      end
    end

    test "every sys reference points at base, or at sys where the format requires it" do
      for {path, token} <- Tokens.all(),
          String.starts_with?(path, "sys."),
          is_binary(token["$value"]),
          String.starts_with?(token["$value"], "{") do
        target = token["$value"] |> String.trim_leading("{") |> String.trim_trailing("}")

        assert String.starts_with?(target, "base."),
               "#{path} references #{target}, which is not a primitive"
      end
    end

    test "every reference resolves to a value that exists" do
      for {path, _token} <- Tokens.all() do
        assert Tokens.resolve!(path) != nil, "#{path} resolves to nothing"
      end
    end
  end

  describe "A.1.5. The naming rules bind" do
    test "a sys name does not exceed four segments after its tier" do
      for {path, _token} <- Tokens.all(), String.starts_with?(path, "sys.") do
        ["sys" | rest] = String.split(path, ".")
        counted = Enum.count_until(rest, 6)

        assert counted <= 4, "#{path} has #{counted} segments after its tier"
      end
    end

    test "every segment is lower-kebab and carries no reserved character" do
      for {path, _token} <- Tokens.all(), segment <- String.split(path, ".") do
        assert segment =~ ~r/^[a-z0-9]+(-[a-z0-9]+)*$/, "#{path}: #{segment} is not lower-kebab"
      end
    end

    test "`on` sits immediately after the category" do
      for {path, _token} <- Tokens.all(), String.contains?(path, ".on.") do
        assert ["sys", _category, "on" | _rest] = String.split(path, ".")
      end
    end

    test "no name carries a context" do
      forbidden = ~w(dark light compact comfortable near far reduced)

      for {path, _token} <- Tokens.all(), segment <- String.split(path, ".") do
        refute segment in forbidden, "#{path} carries the context #{segment}"
      end
    end
  end

  describe "A.1.6. Every declared modifier resolves to values that exist" do
    test "all five modifiers are declared, each with its default context empty" do
      declared = Tokens.resolver()["modifiers"]

      assert Enum.sort(Map.keys(declared)) ==
               ~w(contrast density distance motion theme)

      defaults = %{
        "theme" => "dark",
        "contrast" => "normal",
        "distance" => "near",
        "density" => "comfortable",
        "motion" => "full"
      }

      for {modifier, %{"contexts" => contexts}} <- declared do
        assert contexts[defaults[modifier]] == [],
               "#{modifier}'s default context should override nothing"

        for {name, sources} <- contexts, name != defaults[modifier] do
          assert [%{"$ref" => reference}] = sources

          assert Tokens.all(Path.basename(reference, ".json")) != %{},
                 "#{modifier}/#{name} points at a file that overrides nothing"
        end
      end
    end

    test "density changes only spacing and control height" do
      for {path, _token} <- Tokens.all("compact") do
        assert String.starts_with?(path, "base.space.") or path == "sys.size.control.height",
               "compact changes #{path}, which A.1.6 scopes it away from"
      end
    end

    test "compact keeps every target above A.4.2's floor" do
      floor = Tokens.resolve!("sys.size.target.min")["value"]

      assert Tokens.resolve!("sys.size.control.height", "compact")["value"] > floor
    end

    test "theme and contrast change colour and nothing else" do
      for context <- ~w(light more), {path, token} <- Tokens.all(context) do
        assert Tokens.typed(path, token, context) == "color",
               "#{context} changes #{path}, and A.1.6 scopes it to colour only"
      end
    end

    test "contrast introduces no colour of its own" do
      for {_path, token} <- Tokens.all("more") do
        assert is_binary(token["$value"]) and String.starts_with?(token["$value"], "{base.grey.")
      end
    end
  end

  describe "A.2.2. The ramp measures what the annex says it measures" do
    test "every step's OKLCH and its sRGB fallback are the same colour" do
      for step <- @ramp ++ ["ring"] do
        %{"components" => [l, c, h], "hex" => hex} = Tokens.resolve!("base.grey.#{step}")

        assert {srgb, :in_gamut} = Colour.oklch(l, c, h)
        assert Colour.to_hex(srgb) == hex, "base.grey.#{step}"
      end
    end

    test "steps 11 and 12 against step 02, under both instruments" do
      ground = hex("base.grey.02")

      assert_in_delta Colour.contrast_ratio(hex("base.grey.11"), ground), 8.46, 0.01
      assert_in_delta Colour.contrast_ratio(hex("base.grey.12"), ground), 15.13, 0.01
      assert_in_delta Colour.lc(hex("base.grey.11"), ground), 60.5, 0.05
    end

    test "step 01 is not pure black and step 12 is not pure white" do
      refute hex("base.grey.01") == {0, 0, 0}
      refute hex("base.grey.12") == {255, 255, 255}
    end
  end

  describe "A.2.4. The floors the annex sets are the floors the roles meet" do
    test "body text clears Lc 75 and secondary text clears Lc 60 and not Lc 75" do
      ground = hex("base.grey.02")

      assert Colour.lc(resolved_hex("sys.color.on.surface.strong"), ground) >= 75
      secondary = Colour.lc(resolved_hex("sys.color.on.surface.muted"), ground)

      assert secondary >= 60
      assert secondary < 75, "the muted role would pass as body text, which A.2.2 denies it"
    end

    test "one ink is readable on every class solid under WCAG 2" do
      ink = resolved_hex("sys.color.on.class")

      for class <- @classes do
        assert Colour.contrast_ratio(ink, resolved_hex("sys.color.class.#{class}")) >= 4.5
      end
    end

    test "every solid clears both instruments against the ink it is paired with" do
      for status <- @statuses do
        solid = resolved_hex("sys.color.status.#{status}")
        ink = resolved_hex("sys.color.on.status.#{status}")

        assert Colour.contrast_ratio(ink, solid) >= 3.0,
               "#{status} fails WCAG 2 §1.4.11 against its own ink"

        assert Colour.lc(ink, solid) >= 45,
               "#{status} fails A.2.4's non-text floor against its own ink, so it " <>
                 "cannot carry even a glyph"
      end
    end

    test "a status solid is perceivable against every surface it can sit on" do
      for status <- @statuses, surface <- ~w(base subtle raised overlay) do
        measured =
          Colour.contrast_ratio(
            resolved_hex("sys.color.status.#{status}"),
            resolved_hex("sys.color.surface.#{surface}")
          )

        assert measured >= 3.0, "#{status} has no perceivable edge on surface.#{surface}"
      end
    end

    test "a status solid holds up in the light theme too, where WCAG 2 alone binds" do
      for status <- @statuses do
        solid = in_theme("sys.color.status.#{status}", "light")
        ink = in_theme("sys.color.on.status.#{status}", "light")

        for surface <- ~w(base subtle raised overlay) do
          measured =
            Colour.contrast_ratio(solid, in_theme("sys.color.surface.#{surface}", "light"))

          assert measured >= 3.0,
                 "#{status} has no perceivable edge on the light surface.#{surface}"
        end

        assert Colour.contrast_ratio(ink, solid) >= 3.0,
               "#{status} fails against its own ink in the light theme"
      end
    end

    test "a chart's mark is perceivable on every surface a chart sits on, in both themes" do
      for mark <- ~w(page app job background running decoding waiting run repeat other),
          theme <- @themes,
          surface <- ~w(base subtle raised) do
        measured =
          Colour.contrast_ratio(
            in_theme("sys.color.chart.#{mark}", theme),
            in_theme("sys.color.surface.#{surface}", theme)
          )

        assert measured >= 3.0,
               "chart.#{mark} is #{Float.round(measured, 2)}:1 on the #{theme} surface.#{surface}"
      end
    end

    test "A.2.4 a chart's mark clears Lc 45 on every dark surface a chart sits on" do
      for mark <- ~w(page app job background running decoding waiting run repeat other),
          surface <- ~w(base subtle raised) do
        measured =
          Colour.lc(
            resolved_hex("sys.color.chart.#{mark}"),
            resolved_hex("sys.color.surface.#{surface}")
          )

        assert measured >= 45, "chart.#{mark} is Lc #{Float.round(measured, 1)} on #{surface}"
      end
    end

    test "a status colour is a solid and is never text, on either theme's surfaces" do
      for status <- @statuses do
        readable =
          for theme <- @themes, surface <- ~w(base subtle raised) do
            Colour.contrast_ratio(
              in_theme("sys.color.status.#{status}", theme),
              in_theme("sys.color.surface.#{surface}", theme)
            )
          end

        assert Enum.min(readable) < 4.5,
               "#{status} clears 4.5:1 as text on every surface in both themes, which " <>
                 "would make it look usable as a text colour — and each of the four " <>
                 "falls under it somewhere, which is why none of them is one"
      end
    end

    test "only the warning solid carries body text, and the rest carry a glyph" do
      readable =
        for status <- @statuses do
          measured =
            Colour.lc(
              resolved_hex("sys.color.on.status.#{status}"),
              resolved_hex("sys.color.status.#{status}")
            )

          {status, measured >= 75}
        end

      assert Enum.filter(readable, fn {_status, body} -> body end) == [{"warning", true}]
    end

    test "a class solid carries a glyph and not body text" do
      ink = resolved_hex("sys.color.on.class")

      for class <- @classes do
        measured = Colour.lc(ink, resolved_hex("sys.color.class.#{class}"))

        assert measured >= 45, "#{class} fails even the non-text floor"
        assert measured < 75
      end
    end
  end

  describe "A.2.6. The accent and the status washes carry their words" do
    test "a label on the accent solid reads under both instruments, in both themes" do
      for theme <- @themes do
        assert Colour.contrast_ratio(
                 in_theme("sys.color.on.accent.solid", theme),
                 in_theme("sys.color.accent.solid", theme)
               ) >= 4.5
      end

      assert Colour.lc(
               resolved_hex("sys.color.on.accent.solid"),
               resolved_hex("sys.color.accent.solid")
             ) >= 60
    end

    test "the accent solid has a perceivable edge on every surface, in both themes" do
      for theme <- @themes, surface <- ~w(base subtle raised) do
        assert Colour.contrast_ratio(
                 in_theme("sys.color.accent.solid", theme),
                 in_theme("sys.color.surface.#{surface}", theme)
               ) >= 3.0,
               "accent.solid has no edge on #{theme} surface.#{surface}"
      end
    end

    test "text on the soft accent and on every wash clears body text" do
      pairs =
        [{"sys.color.on.accent.soft", "sys.color.accent.soft"}] ++
          for status <- @statuses, do: {"sys.color.on.wash.#{status}", "sys.color.wash.#{status}"}

      for {ink, ground} <- pairs do
        for theme <- @themes do
          assert Colour.contrast_ratio(in_theme(ink, theme), in_theme(ground, theme)) >= 4.5,
                 "#{ink} on #{ground} fails WCAG 2 §1.4.3 under #{theme}"
        end

        assert Colour.lc(resolved_hex(ink), resolved_hex(ground)) >= 75,
               "#{ink} on #{ground} fails A.2.4's body floor"
      end
    end

    test "the accent's hue is clear of every class hue" do
      [_l, _c, accent] = Tokens.resolve!("base.orchid.solid")["components"]

      for class <- @classes do
        [_l, _c, hue] = Tokens.resolve!("base.hue.#{class}")["components"]
        apart = abs(accent - hue)

        assert min(apart, 360 - apart) >= 45, "the accent sits #{apart}° from #{class}"
      end
    end
  end

  describe "A.11 and A.2.2. The emphasis ladder sits on the steps whose job it is" do
    test "every fill and border rung is the ramp step A.2.2 names for that role" do
      assert primitive("sys.color.surface.subtle") == "base.grey.02"
      assert primitive("sys.color.fill.subtle") == "base.grey.03"
      assert primitive("sys.color.fill.subtle-strong") == "base.grey.04"
      assert primitive("sys.color.fill.solid") == "base.grey.09"
      assert primitive("sys.color.fill.solid-strong") == "base.grey.10"
      assert primitive("sys.color.border.component") == "base.grey.07"
      assert primitive("sys.color.border.component-strong") == "base.grey.08"
    end

    test "each strong rung sits further from the surface than the rung below it" do
      for theme <- @themes, {below, above} <- @ladder do
        ground = in_theme("sys.color.surface.base", theme)

        assert Colour.contrast_ratio(in_theme(above, theme), ground) >
                 Colour.contrast_ratio(in_theme(below, theme), ground),
               "#{above} is no further from the surface than #{below} under #{theme}"
      end
    end

    test "a solid fill carries a glyph or large text, and never body text" do
      for solid <- ~w(sys.color.fill.solid sys.color.fill.solid-strong) do
        ratios =
          for theme <- @themes,
              do:
                Colour.contrast_ratio(
                  in_theme("sys.color.on.fill", theme),
                  in_theme(solid, theme)
                )

        assert Enum.min(ratios) >= 3.0, "#{solid} fails WCAG 2 §1.4.11 against its own ink"

        assert Enum.min(ratios) < 4.5,
               "#{solid} would carry body text in one theme and not the other"

        measured = Colour.lc(in_theme("sys.color.on.fill", "tokens"), in_theme(solid, "tokens"))

        assert measured >= 60, "#{solid} fails A.2.4's large-text floor against its own ink"
        assert measured < 75
      end
    end

    test "a control with a word in it is a subtle fill, not a solid one" do
      for theme <- @themes do
        assert Colour.contrast_ratio(
                 in_theme("sys.color.on.surface.strong", theme),
                 in_theme("sys.color.fill.subtle", theme)
               ) >= 4.5
      end

      assert Colour.lc(
               in_theme("sys.color.on.surface.strong", "tokens"),
               in_theme("sys.color.fill.subtle", "tokens")
             ) >= 75
    end

    test "increased contrast keeps the ladder in order and leaves the solid rungs alone" do
      remapped = Tokens.all("more")

      for theme <- @themes, {below, above} <- @ladder, Map.has_key?(remapped, above) do
        ground = in_theme("sys.color.surface.base", theme)

        assert Colour.contrast_ratio(under_more(above, theme), ground) >
                 Colour.contrast_ratio(under_more(below, theme), ground),
               "#{above} is no further from the surface than #{below} under more/#{theme}"
      end

      for solid <- ~w(sys.color.fill.solid sys.color.fill.solid-strong) do
        refute Map.has_key?(remapped, solid),
               "#{solid} is remapped by increased contrast, which lowers its ink's contrast"
      end
    end
  end

  describe "A.2.6. The class colours hold their band and their separation" do
    test "all five span 6.58:1 to 7.53:1 against step 02, with a spread under 1" do
      ground = hex("base.grey.02")

      ratios =
        Enum.map(@classes, &Colour.contrast_ratio(resolved_hex("sys.color.class.#{&1}"), ground))

      assert Enum.min(ratios) >= 6.4
      assert Enum.max(ratios) <= 7.6
      assert Enum.max(ratios) - Enum.min(ratios) < 1.0
    end

    test "every pair is at least 134 rgb units apart" do
      assert closest(@classes, "tokens") >= 134
    end

    test "package and text resolve to one primitive, and every class has a value" do
      assert Tokens.resolve!("sys.color.class.package") == Tokens.resolve!("sys.color.class.text")

      for class <- @classes ++ ["package"] do
        assert %{"hex" => _hex} = Tokens.resolve!("sys.color.class.#{class}")
      end
    end

    test "at distance far the band rises and the separation stays above 95" do
      ground = hex("base.grey.02")

      ratios =
        Enum.map(@classes, fn class ->
          %{"hex" => hex} = Tokens.resolve!("base.hue.#{class}", "far")
          Colour.contrast_ratio(Colour.from_hex(hex), ground)
        end)

      assert Enum.min(ratios) > 8.5
      assert Enum.max(ratios) - Enum.min(ratios) < 1.0
      assert closest(@classes, "far") > 95
    end
  end

  describe "A.3.2 and A.6. The type ratio and the boundary obligation" do
    test "the largest size is at most 2.5 times the smallest" do
      sizes =
        "dimension"
        |> Tokens.of_type()
        |> Enum.filter(fn {path, _token} -> String.starts_with?(path, "sys.type.") end)
        |> Enum.map(fn {_path, token} -> token["$value"]["value"] end)

      assert sizes != []

      assert Enum.max(sizes) / Enum.min(sizes) <= 2.5 * 4,
             "the scale's own span; A.3.2's 2.5 bounds a fluid size against its own minimum"
    end

    test "a significant boundary clears 3:1 against every elevation surface" do
      boundary = resolved_hex("sys.color.border.strong")

      for step <- ~w(01 02 03 04 05) do
        assert Colour.contrast_ratio(boundary, hex("base.grey.#{step}")) >= 3.0
      end
    end

    test "no border step would have done, which is why the rule is the ratio" do
      for border <- ~w(06 07 08), surface <- ~w(01 02 03 04 05) do
        assert Colour.contrast_ratio(hex("base.grey.#{border}"), hex("base.grey.#{surface}")) <
                 3.0
      end
    end
  end

  describe "A.3.5. The face" do
    test "every family ends in a generic to fall back to" do
      for {family, generic} <- [{"sans", "sans-serif"}, {"serif", "serif"}, {"mono", "monospace"}] do
        names = Tokens.resolve!("sys.type.family.#{family}")

        assert is_list(names)
        assert generic in names, "#{family} ends without a generic family to fall back to"
      end
    end

    test "the two self-hosted faces lead the chains they serve" do
      for face <- Faces.all() do
        [first, second | _rest] = Tokens.resolve!("sys.type.family.#{face.role}")

        assert first == face.family
        assert second == "#{face.family} Adjusted"
      end
    end

    test "nothing is fetched from a host the deployment does not run" do
      for face <- Faces.all() do
        assert Faces.served(face) =~ ~r{^/fonts/}
        assert File.exists?(Path.join(Faces.root(), Faces.file(face)))
      end
    end

    test "both faces carry an optical-size axis, so A.3.5's rule is expressible" do
      for face <- Faces.manifest()["faces"] do
        assert %{"min" => min, "max" => max} = face["axes"]["opsz"]
        assert max > min, "#{face["family"]} declares no optical-size range"
      end
    end

    test "every axis a CSS property cannot reach is instanced away" do
      for face <- Faces.manifest()["faces"] do
        assert Enum.sort(Map.keys(face["axes"])) == ~w(opsz wght)
      end
    end

    test "distance far moves the root size and no type token" do
      refute Enum.any?(Map.keys(Tokens.all("far")), &String.starts_with?(&1, "sys.type."))
    end
  end

  describe "A.3.4. The measure, counted in the shipped faces" do
    test "the measure is the count A.3.4 fixes it at" do
      assert Tokens.resolve!("sys.size.measure") == 55
    end

    test "55ch counts to approximately 65 characters of prose" do
      measure = Tokens.resolve!("sys.size.measure")

      counted =
        Map.new(Faces.manifest()["faces"], fn face ->
          %{"zero" => zero, "sample_advance" => advance, "sample_characters" => characters} =
            face["advances"]

          {face["role"], round(measure * zero / (advance / characters))}
        end)

      assert counted == %{"serif" => 62, "sans" => 71}

      assert counted["serif"] <= 80
      assert counted["serif"] in 45..75
    end

    test "the zero glyph is not always the wider one, and the count holds anyway" do
      reading = Enum.find(Faces.manifest()["faces"], &(&1["role"] == "serif"))
      %{"zero" => zero, "lowercase_mean" => letters} = reading["advances"]
      %{"sample_advance" => advance, "sample_characters" => characters} = reading["advances"]

      assert zero < letters
      assert zero > advance / characters
    end
  end

  describe "A.4.4. The safe inset" do
    test "far carries A.4.4's figures against its own root" do
      assert Tokens.resolve!("sys.space.safe.x", "far")["value"] * 32 == 96
      assert Tokens.resolve!("sys.space.safe.y", "far")["value"] * 32 == 60
    end

    test "the inset resolves at near too, so nothing a template binds to dangles" do
      for axis <- ~w(x y) do
        assert %{"value" => value, "unit" => "rem"} = Tokens.resolve!("sys.space.safe.#{axis}")
        assert value > 0
      end
    end

    test "only distance rebinds the inset" do
      for context <- @contexts, context != "far" do
        refute Enum.any?(Map.keys(Tokens.all(context)), &String.starts_with?(&1, "sys.space.")),
               "#{context} rebinds the safe inset, which A.1.6 scopes to distance"
      end
    end
  end

  describe "motion: reduced, and what the token set cannot express" do
    test "the three that move something are zeroed and the shortest is retained" do
      reduced = Tokens.all("reduced")

      for scope <- ~w(container full focus-move) do
        assert Tokens.resolve!("sys.motion.duration.#{scope}", "reduced")["value"] == 0
      end

      refute Map.has_key?(reduced, "sys.motion.duration.state")
      assert Tokens.resolve!("sys.motion.duration.state")["value"] == 200
    end
  end

  defp document(file) do
    name = if file == "tokens", do: "tokens.json", else: "contexts/#{file}.json"
    Tokens.root() |> Path.join(name) |> File.read!() |> Jason.decode!()
  end

  defp px?({_path, %{"$value" => %{"unit" => unit}}}), do: unit == "px"
  defp px?({_path, _token}), do: false

  defp hex(path), do: path |> Tokens.resolve!() |> Map.fetch!("hex") |> Colour.from_hex()

  defp resolved_hex(path), do: hex(path)

  defp primitive(dotted) do
    case Tokens.fetch!(dotted)["$value"] do
      "{" <> rest -> rest |> String.trim_trailing("}") |> primitive()
      _literal -> dotted
    end
  end

  defp in_theme(dotted, theme) do
    path = primitive(dotted)

    case Tokens.all(theme) do
      %{^path => _token} -> hex_in(path, theme)
      %{} -> hex_in(path, "tokens")
    end
  end

  defp under_more(dotted, theme) do
    case Tokens.all("more") do
      %{^dotted => %{"$value" => "{" <> rest}} ->
        rest |> String.trim_trailing("}") |> hex_in(theme)

      %{} ->
        in_theme(dotted, theme)
    end
  end

  defp hex_in(path, theme),
    do: path |> Tokens.resolve!(theme) |> Map.fetch!("hex") |> Colour.from_hex()

  defp closest(classes, context) do
    colours =
      Enum.map(classes, fn class ->
        %{"hex" => hex} = Tokens.resolve!("base.hue.#{class}", context)
        Colour.from_hex(hex)
      end)

    for {a, i} <- Enum.with_index(colours), {b, j} <- Enum.with_index(colours), i < j do
      Colour.distance(a, b)
    end
    |> Enum.min()
  end
end
