defmodule Pluteus.Design.Build do
  @moduledoc "Generates the interface stylesheet from the token file."

  alias Pluteus.Design.Faces
  alias Pluteus.Design.Tokens

  @breakpoints [{"sm", "40rem"}, {"md", "48rem"}, {"lg", "64rem"}, {"xl", "80rem"}]

  @namespaces %{
    "grey" => "color",
    "hue" => "color",
    "ink" => "color",
    "orchid" => "color",
    "plot" => "color",
    "signal" => "color",
    "tint" => "color",
    "tint-ink" => "color",
    "space" => "spacing"
  }

  @queries %{
    {"theme", "light"} => "(prefers-color-scheme: light)",
    {"contrast", "more"} => "(prefers-contrast: more)",
    {"motion", "reduced"} => "(prefers-reduced-motion: reduce)",
    {"density", "compact"} => "(pointer: fine) and (not (any-pointer: coarse))"
  }

  @forced %{
    "sys.color.accent.solid" => "AccentColor",
    "sys.color.accent.soft" => "SelectedItem",
    "sys.color.accent.deep" => "AccentColor",
    "sys.color.on.accent.solid" => "AccentColorText",
    "sys.color.on.accent.soft" => "SelectedItemText",
    "sys.color.wash.error" => "Canvas",
    "sys.color.wash.warning" => "Canvas",
    "sys.color.wash.success" => "Canvas",
    "sys.color.wash.info" => "Canvas",
    "sys.color.on.wash.error" => "CanvasText",
    "sys.color.on.wash.warning" => "CanvasText",
    "sys.color.on.wash.success" => "CanvasText",
    "sys.color.on.wash.info" => "CanvasText",
    "sys.color.border.component" => "ButtonBorder",
    "sys.color.border.component-strong" => "ButtonBorder",
    "sys.color.border.strong" => "ButtonBorder",
    "sys.color.border.subtle" => "ButtonBorder",
    "sys.color.chart.app" => "CanvasText",
    "sys.color.chart.background" => "CanvasText",
    "sys.color.chart.decoding" => "CanvasText",
    "sys.color.chart.job" => "CanvasText",
    "sys.color.chart.other" => "CanvasText",
    "sys.color.chart.page" => "CanvasText",
    "sys.color.chart.repeat" => "CanvasText",
    "sys.color.chart.run" => "CanvasText",
    "sys.color.chart.running" => "CanvasText",
    "sys.color.chart.waiting" => "CanvasText",
    "sys.color.class.audio" => "CanvasText",
    "sys.color.class.image" => "CanvasText",
    "sys.color.class.package" => "CanvasText",
    "sys.color.class.software" => "CanvasText",
    "sys.color.class.text" => "CanvasText",
    "sys.color.class.video" => "CanvasText",
    "sys.color.fill.solid" => "Highlight",
    "sys.color.fill.solid-strong" => "Highlight",
    "sys.color.fill.subtle" => "Canvas",
    "sys.color.fill.subtle-strong" => "Canvas",
    "sys.color.focus.ring" => "Highlight",
    "sys.color.on.class" => "Canvas",
    "sys.color.on.fill" => "HighlightText",
    "sys.color.on.status.error" => "Canvas",
    "sys.color.on.status.info" => "Canvas",
    "sys.color.on.status.success" => "Canvas",
    "sys.color.on.status.warning" => "Canvas",
    "sys.color.on.surface.muted" => "CanvasText",
    "sys.color.on.surface.strong" => "CanvasText",
    "sys.color.status.error" => "CanvasText",
    "sys.color.status.info" => "CanvasText",
    "sys.color.status.success" => "CanvasText",
    "sys.color.status.warning" => "CanvasText",
    "sys.color.surface.base" => "Canvas",
    "sys.color.surface.overlay" => "Canvas",
    "sys.color.surface.raised" => "Canvas",
    "sys.color.surface.subtle" => "Canvas"
  }

  @measure "sys.size.measure"

  @doc "The whole stylesheet, as one string."
  @spec stylesheet() :: String.t()
  def stylesheet do
    [
      faces(),
      primitives(),
      semantics(),
      contexts(),
      reading_themes(),
      forced(),
      registrations()
    ]
    |> Enum.join("\n")
  end

  @doc "The system colour keyword each colour role is rebound to under forced colours."
  @spec forced_colours() :: %{String.t() => String.t()}
  def forced_colours do
    roles = colour_roles()
    unbound = roles -- Map.keys(@forced)
    unknown = Map.keys(@forced) -- roles

    unless unbound == [] and unknown == [] do
      raise ArgumentError,
            "A.2.7 rebinds every colour role under forced colours: " <>
              "unbound #{inspect(unbound)}, not in the token file #{inspect(unknown)}"
    end

    @forced
  end

  @doc "Writes the stylesheet under assets/css/ and returns its path."
  @spec write!() :: Path.t()
  def write! do
    target = Path.join(File.cwd!(), "assets/css/tokens.css")
    File.write!(target, stylesheet())
    target
  end

  defp faces, do: Enum.map_join(Faces.manifest()["faces"], "\n", &face/1)

  defp face(%{"axes" => axes, "metrics" => metrics} = face) do
    %{"wght" => weight, "opsz" => _optical} = axes

    """
    @font-face {
      font-family: "#{face["family"]}";
      src: url("#{face["served"]}") format("woff2");
      font-weight: #{bound(weight["min"])} #{bound(weight["max"])};
      font-style: normal;
      font-display: swap;
      font-optical-sizing: auto;
      unicode-range: #{Faces.latin()};
    }

    @font-face {
      font-family: "#{face["family"]} Adjusted";
      src: #{locals(face["role"])};
      ascent-override: #{ratio(metrics["ascender"], metrics["units_per_em"])};
      descent-override: #{ratio(abs(metrics["descender"]), metrics["units_per_em"])};
      line-gap-override: #{ratio(metrics["line_gap"], metrics["units_per_em"])};
    }
    """
  end

  defp locals("sans") do
    ~s|local("Arial"), local("Helvetica Neue"), local("Liberation Sans"), local("DejaVu Sans")|
  end

  defp locals("serif") do
    ~s|local("Georgia"), local("Times New Roman"), local("Liberation Serif"), local("DejaVu Serif")|
  end

  defp ratio(value, units_per_em) do
    percentage = Float.round(value / units_per_em * 100, 2)

    if percentage == Float.round(percentage), do: "#{round(percentage)}%", else: "#{percentage}%"
  end

  defp bound(number) when is_float(number), do: number |> round() |> Integer.to_string()
  defp bound(number) when is_integer(number), do: Integer.to_string(number)

  defp primitives do
    declarations =
      "base"
      |> tier()
      |> Enum.map(fn {path, token} -> declaration(path, token) end)

    scale = [""]

    type =
      Enum.flat_map(type_paths(), fn path ->
        name = path |> String.replace_prefix("sys.type.", "") |> String.replace(".", "-")

        [
          "  --text-#{name}: #{css(Tokens.resolve!(path))};",
          "  --text-#{name}--line-height: #{Tokens.resolve!(leading_for(path))};"
        ]
      end)

    weights =
      [""] ++
        Enum.map(~w(regular medium semibold), fn name ->
          "  --font-weight-#{name}: #{css(Tokens.resolve!("sys.weight.#{name}"))};"
        end)

    rest = [
      "",
      "  --radius-sm: #{css(Tokens.resolve!("sys.shape.radius.sm"))};",
      "  --radius-md: #{css(Tokens.resolve!("sys.shape.radius.md"))};",
      "  --radius-lg: #{css(Tokens.resolve!("sys.shape.radius.lg"))};",
      "  --radius-full: #{css(Tokens.resolve!("sys.shape.radius.full"))};",
      "  --ease-enter: #{css(Tokens.resolve!("sys.motion.easing.enter"))};",
      "  --ease-exit: #{css(Tokens.resolve!("sys.motion.easing.exit"))};",
      "  --ease-standard: #{css(Tokens.resolve!("sys.motion.easing.standard"))};",
      "",
      "  --font-sans: #{css(Tokens.resolve!("sys.type.family.sans"))};",
      "  --font-serif: #{css(Tokens.resolve!("sys.type.family.serif"))};",
      "  --font-mono: #{css(Tokens.resolve!("sys.type.family.mono"))};",
      ""
    ]

    breaks = Enum.map(@breakpoints, fn {name, at} -> "  --breakpoint-#{name}: #{at};" end)

    reset = [
      "  --*: initial;",
      ""
    ]

    block("@theme", reset ++ declarations ++ scale ++ type ++ weights ++ rest ++ breaks)
  end

  defp semantics do
    declarations =
      "sys"
      |> tier()
      |> Enum.reject(fn {path, _token} -> String.starts_with?(path, "sys.type.family") end)
      |> Enum.map(fn {path, token} -> declaration(path, token) end)

    root = [
      "  --root-size: 16px;",
      "  font-size: var(--root-size);",
      "",
      "  --sys-spacing-base: var(--spacing-050);",
      ""
    ]

    block(":root", root ++ declarations)
  end

  defp contexts do
    Enum.map_join(Tokens.overrides(), "\n", fn {modifier, name} ->
      context(modifier, name) <> preference(modifier, name)
    end)
  end

  defp context(modifier, name) do
    block(~s(:root[data-#{modifier}="#{name}"]), overrides(name))
  end

  defp preference(modifier, name) do
    case @queries[{modifier, name}] do
      nil ->
        ""

      query ->
        declarations =
          overrides(name)
          |> Enum.join("\n")
          |> String.split("\n")
          |> Enum.map_join("\n", &("  " <> &1))

        "\n@media #{query} {\n" <>
          ~s|  :root:not([data-#{modifier}]) {\n| <> declarations <> "\n  }\n}\n"
    end
  end

  defp overrides(name) do
    declarations =
      name
      |> Tokens.all()
      |> Enum.sort()
      |> Enum.map(fn {path, token} -> declaration(path, token, name) end)

    extra = if name == "far", do: ["  --root-size: 32px;"], else: []

    extra ++ declarations
  end

  defp reading_themes do
    roles = colour_declarations(Tokens.all())

    themes =
      for {"theme", name} <- Tokens.overrides(),
          do: reading_theme(name, roles ++ overrides(name))

    Enum.join(
      [reading_theme("dark", authored(themed_paths()) ++ roles) | themes] ++
        [region_contexts()],
      "\n"
    )
  end

  defp reading_theme(name, declarations) do
    block(~s(:root [data-reading-theme="#{name}"]), declarations)
  end

  defp region_contexts do
    Enum.map_join(Tokens.overrides(), "\n", fn {modifier, name} ->
      case colour_declarations(Tokens.all(name), name) do
        [] ->
          ""

        roles ->
          block(~s(:root[data-#{modifier}="#{name}"] [data-reading-theme]), roles) <>
            region_preference(modifier, name, roles)
      end
    end)
  end

  defp region_preference(modifier, name, roles) do
    case @queries[{modifier, name}] do
      nil ->
        ""

      query ->
        declarations =
          roles |> Enum.join("\n") |> String.split("\n") |> Enum.map_join("\n", &("  " <> &1))

        "\n@media #{query} {\n" <>
          ~s|  :root:not([data-#{modifier}]) [data-reading-theme] {\n| <>
          declarations <> "\n  }\n}\n"
    end
  end

  defp colour_declarations(tokens, context \\ "tokens") do
    tokens
    |> Enum.filter(fn {path, token} ->
      String.starts_with?(path, "sys.color.") and colour?(path, token)
    end)
    |> Enum.sort()
    |> Enum.map(fn {path, token} -> declaration(path, token, context) end)
  end

  defp themed_paths do
    for {"theme", name} <- Tokens.overrides(),
        {path, _token} <- Tokens.all(name),
        uniq: true,
        do: path
  end

  defp authored(paths) do
    wanted = MapSet.new(paths)

    Tokens.all()
    |> Enum.filter(fn {path, _token} -> MapSet.member?(wanted, path) end)
    |> Enum.sort()
    |> Enum.map(fn {path, token} -> declaration(path, token) end)
  end

  defp forced do
    declarations =
      forced_colours()
      |> Enum.sort()
      |> Enum.map_join("\n", fn {path, keyword} -> "    #{variable(path)}: #{keyword};" end)

    """
    @media (forced-colors: active) {
      :root:root, :root:root [data-reading-theme] {
    #{declarations}
      }
    }
    """
  end

  defp colour_roles do
    for {path, token} <- tier("sys"),
        String.starts_with?(path, "sys.color."),
        colour?(path, token),
        do: path
  end

  defp registrations do
    declarations =
      "sys"
      |> tier()
      |> Enum.filter(fn {path, token} ->
        String.starts_with?(path, "sys.color.") and colour?(path, token)
      end)
      |> Enum.map(fn {path, _token} ->
        name = path |> String.replace_prefix("sys.color.", "") |> String.replace(".", "-")
        "  --color-#{name}: var(#{variable(path)});"
      end)

    spacing = [
      "",
      "  --spacing: var(--sys-spacing-base);"
    ]

    sizes =
      [""] ++
        Enum.map(size_paths(), fn path ->
          name = path |> String.replace_prefix("sys.size.", "") |> String.replace(".", "-")
          "  --spacing-#{name}: var(#{variable(path)});"
        end)

    insets =
      [""] ++
        Enum.map(space_paths(), fn path ->
          name = path |> String.replace_prefix("sys.space.", "") |> String.replace(".", "-")
          "  --spacing-#{name}: var(#{variable(path)});"
        end)

    measure = [
      "",
      "  --container-measure: var(#{variable(@measure)});"
    ]

    block("@theme inline", declarations ++ spacing ++ sizes ++ insets ++ measure)
  end

  defp tier(prefix) do
    Tokens.all()
    |> Enum.filter(fn {path, _token} -> String.starts_with?(path, prefix <> ".") end)
    |> Enum.sort()
  end

  defp type_paths do
    Tokens.all()
    |> Enum.map(fn {path, _token} -> path end)
    |> Enum.filter(&(String.starts_with?(&1, "sys.type.") and not family?(&1)))
    |> Enum.sort()
  end

  defp size_paths do
    Tokens.all()
    |> Enum.map(fn {path, _token} -> path end)
    |> Enum.filter(&(String.starts_with?(&1, "sys.size.") and &1 != @measure))
    |> Enum.sort()
  end

  defp space_paths do
    Tokens.all()
    |> Enum.map(fn {path, _token} -> path end)
    |> Enum.filter(&String.starts_with?(&1, "sys.space."))
    |> Enum.sort()
  end

  defp family?(path), do: String.starts_with?(path, "sys.type.family")

  defp leading_for(path), do: String.replace_prefix(path, "sys.type.", "sys.leading.")

  defp colour?(path, token), do: Tokens.typed(path, token) == "color"

  @doc "The CSS custom property a token path is emitted as."
  @spec variable(String.t()) :: String.t()
  def variable("sys." <> rest), do: "--sys-" <> String.replace(rest, ".", "-")

  def variable("base." <> rest) do
    [category | tail] = String.split(rest, ".")

    case @namespaces[category] do
      nil -> "--base-" <> String.replace(rest, ".", "-")
      "spacing" -> "--spacing-" <> Enum.join(tail, "-")
      namespace -> "--#{namespace}-#{category}-" <> Enum.join(tail, "-")
    end
  end

  defp declaration(path, token, context \\ "tokens") do
    name = variable(path)

    case token["$value"] do
      "{" <> _rest = reference ->
        "  #{name}: var(#{variable(dereference(reference))});"

      %{"colorSpace" => "oklch", "hex" => hex} = colour ->
        "  #{name}: #{hex};\n  #{name}: #{css(colour)};"

      _direct ->
        "  #{name}: #{css(Tokens.resolve!(path, context))}#{bare_unit(path)};"
    end
  end

  defp bare_unit(@measure), do: "ch"
  defp bare_unit(_path), do: ""

  defp dereference("{" <> rest), do: String.trim_trailing(rest, "}")

  defp css(%{"colorSpace" => "oklch", "components" => [l, c, h]}),
    do: "oklch(#{trim(l)} #{trim(c)} #{trim(h)})"

  defp css(%{"colorSpace" => _space, "hex" => hex}), do: hex
  defp css(%{"value" => value, "unit" => unit}), do: "#{trim(value)}#{unit}"
  defp css([a, b, c, d]) when is_number(a), do: "cubic-bezier(#{a}, #{b}, #{c}, #{d})"
  defp css(families) when is_list(families), do: Enum.map_join(families, ", ", &quoted/1)
  defp css(number) when is_number(number), do: trim(number)

  defp quoted(family) do
    if String.contains?(family, " ") and not String.starts_with?(family, "-"),
      do: ~s("#{family}"),
      else: family
  end

  defp trim(number) when is_float(number) do
    number |> :erlang.float_to_binary([:compact, decimals: 6]) |> String.trim_trailing(".0")
  end

  defp trim(number), do: to_string(number)

  defp block(_selector, []), do: ""

  defp block(selector, declarations) do
    "#{selector} {\n" <> Enum.join(declarations, "\n") <> "\n}\n"
  end
end
