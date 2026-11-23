defmodule Pluteus.Design.BuildTest do
  @moduledoc """
  Annex A.10: what the generated stylesheet must be shaped like for a context to do
  anything at all.

  A.10.1 names its own failure mode — "the context attribute does nothing, with no
  error" — which is precisely the kind that no amount of looking at a screen finds.
  So the layers, their order, and the `inline` keyword are asserted rather than
  eyeballed.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Design.Build
  alias Pluteus.Design.Tokens

  setup_all do
    %{css: Build.stylesheet()}
  end

  describe "A.2.7. Under forced colours every colour role is the system's" do
    # CSS Color 4's system colours. A keyword outside the list is no colour at all under
    # forced colours, and a declaration naming one is dropped.
    @system ~w(AccentColor AccentColorText ActiveText ButtonBorder ButtonFace ButtonText
               Canvas CanvasText Field FieldText GrayText Highlight HighlightText LinkText
               Mark MarkText SelectedItem SelectedItemText VisitedText)

    test "every colour role is rebound to a system colour", %{css: css} do
      [_before, block] = String.split(css, "@media (forced-colors: active) {", parts: 2)
      [block | _after] = String.split(block, "\n}\n", parts: 2)

      roles =
        Tokens.all()
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "sys.color."))

      assert roles != []

      for role <- roles do
        variable = Build.variable(role)
        assert [_, keyword] = Regex.run(~r/#{variable}: (\w+);/, block), "#{role} is not rebound"
        assert keyword in @system, "#{role} is rebound to #{keyword}, which is no system colour"
      end
    end

    test "a ground and the ink drawn on it are one of the system's pairs" do
      # A.2.7: "System colours are used in their defined pairs." Each ground is listed
      # with the ink the interface draws on it; a pair either way round is the pair.
      pairs = [
        MapSet.new(~w(Canvas CanvasText)),
        MapSet.new(~w(ButtonFace ButtonText)),
        MapSet.new(~w(Field FieldText)),
        MapSet.new(~w(Highlight HighlightText)),
        MapSet.new(~w(SelectedItem SelectedItemText)),
        MapSet.new(~w(Mark MarkText)),
        MapSet.new(~w(AccentColor AccentColorText))
      ]

      forced = Build.forced_colours()

      drawn =
        for ground <- ~w(surface.base surface.subtle surface.raised surface.overlay
                         fill.subtle fill.subtle-strong),
            ink <- ~w(on.surface.strong on.surface.muted class.audio status.error),
            do: {ground, ink}

      solids =
        [{"fill.solid", "on.fill"}, {"fill.solid-strong", "on.fill"}] ++
          for(
            class <- ~w(audio image package software text video),
            do: {"class.#{class}", "on.class"}
          ) ++
          for status <- ~w(error info success warning),
              do: {"status.#{status}", "on.status.#{status}"}

      for {ground, ink} <- drawn ++ solids do
        bound = MapSet.new([forced["sys.color.#{ground}"], forced["sys.color.#{ink}"]])

        assert bound in pairs,
               "#{ink} on #{ground} is #{inspect(MapSet.to_list(bound))}, which is no system pair"
      end
    end

    test "a boundary is ButtonBorder and a focus indicator Highlight, as A.6 names them" do
      assert %{"sys.color.border.strong" => "ButtonBorder", "sys.color.focus.ring" => "Highlight"} =
               Build.forced_colours()
    end

    test "the rebinding outweighs every context and region that rebinds a role", %{css: css} do
      # `contrast: more` rebinds roles on `:root[data-contrast]` and a reading region on
      # `:root[data-contrast] [data-reading-theme]`, so a bare `:root` after them would lose
      # to both; each forced selector is as specific as the heaviest and comes later.
      assert css =~
               "@media (forced-colors: active) {\n  :root:root, :root:root [data-reading-theme] {"

      forced = index(css, "(forced-colors: active)")
      assert index(css, ":root[data-contrast=\"more\"] {") < forced
      assert index(css, ":root[data-contrast=\"more\"] [data-reading-theme] {") < forced
    end
  end

  describe "A.10.1. Three layers, in this order" do
    test "primitives in the theme layer, semantics outside it, then registrations", %{css: css} do
      theme = index(css, "@theme {")
      root = index(css, ":root {")
      inline = index(css, "@theme inline {")

      assert theme < root, "primitives must be declared before the roles that reference them"
      assert root < inline, "a registration must follow the runtime variable it points at"
    end

    test "layer 3 carries the inline keyword", %{css: css} do
      # Without it the build copies the value at compile time and layer 2's rebinding
      # silently has no effect. This is the assertion that the mechanism exists at all.
      assert css =~ "@theme inline {"
      assert css =~ "--color-surface-raised: var(--sys-color-surface-raised);"
      assert css =~ "--spacing: var(--sys-spacing-base);"
    end

    test "every semantic colour role is registered into Tailwind's namespace", %{css: css} do
      # A.1.4 confines templates to `sys`, and a role with no utility is a role a
      # template cannot use — so each one is registered, and the count is asserted so
      # that adding a role without registering it fails here.
      roles =
        Tokens.all()
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "sys.color."))

      for role <- roles do
        registered = role |> String.replace_prefix("sys.color.", "") |> String.replace(".", "-")
        runtime = role |> String.replace_prefix("sys.", "sys-") |> String.replace(".", "-")

        assert css =~ "--color-#{registered}: var(--#{runtime});",
               "#{role} is not registered in the theme layer"
      end
    end

    test "A.4.2's targets, the control height and A.4.4's inset are utilities", %{css: css} do
      # A floor a component has to write out by hand is a floor each one remembers
      # rather than asks for, so the sizes are registered in the namespace that
      # generates width and height utilities. In layer 3, because `density` rebinds the
      # control height and `distance` the inset, and a layer 1 copy would follow
      # neither.
      inline = scope(css, "@theme inline")

      spaced =
        Map.keys(Tokens.all())
        |> Enum.filter(&String.starts_with?(&1, ["sys.size.", "sys.space."]))
        |> Enum.reject(&(&1 == "sys.size.measure"))

      assert spaced != []

      for path <- spaced do
        [_sys, group | rest] = String.split(path, ".")
        name = Enum.join(rest, "-")
        runtime = path |> String.replace_prefix("sys.", "sys-") |> String.replace(".", "-")

        assert inline =~ "--spacing-#{name}: var(--#{runtime});",
               "#{path} (sys.#{group}) has no utility, so a component cannot ask for it by name"
      end
    end

    test "the measure is registered as a width and not as a spacing step", %{css: css} do
      # A.3.4's measure is a maximum width, so it is the one `sys.size` role outside the
      # spacing namespace: registered where it yields `max-w-measure`, which is what a
      # column of long-form text actually asks for.
      inline = scope(css, "@theme inline")

      assert inline =~ "--container-measure: var(--sys-size-measure);"
      refute inline =~ "--spacing-measure:"
    end

    test "the measure carries the unit the token file cannot hold", %{css: css} do
      # The format's dimension type admits px and rem only, so the measure is authored
      # as the count of zero-advances it is and the build applies `ch`.
      assert css =~ "--sys-size-measure: 55ch;"
    end

    test "a colour carries its sRGB fallback before its OKLCH", %{css: css} do
      # A.2.1 requires both be authored and forbids the build computing either. In CSS
      # that is two declarations, the fallback first, so a renderer that cannot read
      # OKLCH keeps the one it can.
      assert css =~ "--color-grey-01: #101113;\n  --color-grey-01: oklch(0.178 0.004 264);"
    end
  end

  describe "A.10.1. A context is an attribute on the document root" do
    test "every overriding context emits a scope, and no default does", %{css: css} do
      for {modifier, context} <- Tokens.overrides() do
        assert css =~ ~s(:root[data-#{modifier}="#{context}"] {),
               "#{modifier}/#{context} overrides tokens but emits no scope"
      end

      # A default is what the root already carries, so the modifier naming it would
      # reassign nothing. Stated per modifier rather than by the context's name alone,
      # since the same name is meaningful on a region the root's theme has to be
      # overridden inside of.
      for {modifier, default} <- [
            {"theme", "dark"},
            {"contrast", "normal"},
            {"distance", "near"},
            {"density", "comfortable"},
            {"motion", "full"}
          ] do
        refute css =~ ~s(data-#{modifier}="#{default}"] {),
               "#{default} is #{modifier}'s default and needs no scope of its own"
      end
    end

    test "long-form text takes its own theme, in both directions", %{css: css} do
      # A.3.6 makes the theme a person reads in a choice of its own, which the root's
      # own context cannot express: a light pane on a dark interface and a dark pane on
      # a light one are both asked for, and the second needs the authored theme restated
      # because the root has moved it.
      assert css =~ ~s(:root [data-reading-theme="light"] {)
      assert css =~ ~s(:root [data-reading-theme="dark"] {)

      # The authored block states the primitives at their authored values, and each block
      # restates the colour roles: a `var()` resolves on the element declaring it, so a
      # role declared only on the root names the root's ramp inside every region, and
      # rebinding the region's primitives alone changes nothing on screen.
      authored = scope(css, ~s(:root [data-reading-theme="dark"]))
      light = scope(css, ~s(:root [data-reading-theme="light"]))

      assert authored =~ "--color-grey-01: #101113;"

      for block <- [authored, light] do
        assert block =~ "--sys-color-surface-base: var(--color-grey-01);"
        assert block =~ "--sys-color-on-surface-strong: var(--color-grey-12);"
      end

      assert light =~ "--color-grey-01: #fcfcfd;"
    end

    test "a context that moves a role moves it inside a reading region too", %{css: css} do
      # `contrast: more` moves roles rather than primitives, and a region restating the
      # authored roles would undo it inside the region unless the context follows it there.
      more = scope(css, ~s(:root[data-contrast="more"] [data-reading-theme]))

      assert more =~ "--sys-color-on-surface-muted: var(--color-grey-12);"
      assert css =~ "  :root:not([data-contrast]) [data-reading-theme] {"

      assert index(css, ~s(:root [data-reading-theme="light"] {)) <
               index(css, ~s(:root[data-contrast="more"] [data-reading-theme] {))
    end

    test "a context with a media feature also applies before any script runs", %{css: css} do
      # A person who has asked their system for a light theme, more contrast or less
      # motion has already said so, and an interface that honours it only once a script
      # has run shows them the wrong thing first. Each of those three is emitted a
      # second time under its query, guarded by the resolved attribute's absence so a
      # recorded choice wins. The other two have no system signal to read.
      for {modifier, context, query} <- [
            {"theme", "light", "(prefers-color-scheme: light)"},
            {"contrast", "more", "(prefers-contrast: more)"},
            {"motion", "reduced", "(prefers-reduced-motion: reduce)"}
          ] do
        assert css =~ "@media #{query} {\n  :root:not([data-#{modifier}]) {",
               "#{modifier}/#{context} is unreachable without a script"

        assert declarations(css, ~s|  :root:not([data-#{modifier}])|) ==
                 declarations(css, ~s|:root[data-#{modifier}="#{context}"]|),
               "#{modifier}'s query and its attribute scope carry different values"
      end

      for modifier <- ~w(density distance) do
        refute css =~ "[data-#{modifier}])", "#{modifier} has no media feature to read"
      end
    end

    test "density rebinds the spacing base, which is what moves the whole scale",
         %{css: css} do
      # A.4.1's "a density change is one number", end to end: compact rebinds the
      # primitive, the primitive feeds --sys-spacing-base, and that feeds Tailwind's
      # --spacing. Asserted as a chain because breaking any link leaves the attribute
      # doing nothing.
      assert css =~ ~s(:root[data-density="compact"] {)
      assert css =~ "--spacing-050: 0.1875rem;"
      assert css =~ "--sys-spacing-base: var(--spacing-050);"
      assert css =~ "--spacing: var(--sys-spacing-base);"
    end

    test "distance changes the root size and nothing else has to follow it",
         %{css: css} do
      # A.3.3's strategy: one number, and every rem moves with it. The type scale, the
      # target floors, the radii and the focus width are all authored in rem, so none
      # of them appears in the far scope.
      assert css =~ "--root-size: 16px;"
      assert css =~ "font-size: var(--root-size);"

      far = scope(css, ~s(:root[data-distance="far"]))

      assert far =~ "--root-size: 32px;"
      refute far =~ "--sys-type-"
      refute far =~ "--sys-size-target"
    end

    test "theme rebinds primitives and contrast rebinds roles", %{css: css} do
      # The two do different things on purpose, and resolving contrast after theme is
      # what lets `more` pick a further step of whichever ramp theme chose.
      light = scope(css, ~s(:root[data-theme="light"]))
      more = scope(css, ~s(:root[data-contrast="more"]))

      assert light =~ "--color-grey-01:"
      refute light =~ "--sys-color-"

      assert more =~ "--sys-color-on-surface-muted: var(--color-grey-12);"
      refute more =~ "--color-grey-01:"
    end
  end

  describe "A.10.2. Breakpoints are literal" do
    test "the four near breakpoints are declared, and far has none", %{css: css} do
      # A custom property is not a legal value in a media query condition, and a
      # root-size change cannot move a rem breakpoint under any arrangement — which is
      # why `far` has no breakpoints rather than doubled ones.
      for {name, at} <- [{"sm", "40rem"}, {"md", "48rem"}, {"lg", "64rem"}, {"xl", "80rem"}] do
        assert css =~ "--breakpoint-#{name}: #{at};"
      end

      refute scope(css, ~s(:root[data-distance="far"])) =~ "--breakpoint"
    end
  end

  defp index(css, needle) do
    [before | _rest] = String.split(css, needle, parts: 2)
    byte_size(before)
  end

  defp scope(css, selector) do
    [_before, rest] = String.split(css, selector <> " {", parts: 2)
    [inside | _after] = String.split(rest, "\n}", parts: 2)
    inside
  end

  # A scope's declarations, whitespace and order discarded, so a nested copy can be
  # compared against the scope it must agree with.
  defp declarations(css, selector) do
    css
    |> scope(selector)
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&String.ends_with?(&1, ";"))
    |> Enum.sort()
  end
end
