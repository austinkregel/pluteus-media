defmodule PluteusWeb.Icon do
  @moduledoc """
  The glyph, drawn inline from the vendored set (Annex A.8).

  A.8.1 requires icons be "inline vectors taking their colour from the text colour,
  for A.2.7's reason". Forced colours override `background-color` (A.2.7), so a glyph
  carried as a background renders as nothing. An inline vector painted with `currentColor`
  takes the colour the mode substitutes.

  ## The drawing decides the size

  A.8.2 binds one variant to each size band. The name's suffix selects it, and `class`
  never sets a size. `size` reaches A.8.2's television figures, 80 px minimum and 96
  preferred; only the 24 grid admits them.

  ## The vocabulary is what is vendored

  The names come from `Pluteus.Design.Icons`. The drawings are read at compile time from
  what `mix icons.vendor` wrote. A literal name outside the set fails to compile. A name
  arriving as a value raises at the call site (A.9.5).

  ## A glyph that points along the line turns with it

  Glyphs that point along the line are mirrored in a right-to-left document, by name
  (A.8.9).
  """
  use Phoenix.Component

  alias Pluteus.Design.Glyphs
  alias Pluteus.Design.Icons

  # The vocabulary is what is vendored on disk, not what `Icons.inventory/0` declares. A
  # test checks that the two agree.
  #
  # Read at compile time, so rendering reads no file. Each is an external resource.
  @paths (for {suffix, {grid, _dimension}} <- Icons.bands(),
              path <- Path.wildcard(Path.join([Icons.root(), grid, "*.svg"])) do
            {"hero-" <> Path.basename(path, ".svg") <> suffix, path, grid}
          end)

  for {_name, path, _grid} <- @paths do
    @external_resource path
  end

  # The manifest is rewritten by every run of the vendor task, so a new drawing recompiles
  # this module.
  @external_resource Path.join(Icons.root(), "SOURCES.json")

  @vendored (for {name, path, grid} <- @paths, into: %{} do
               {view_box, paint} = Map.fetch!(Icons.paint(), grid)
               [_opening, rest] = String.split(File.read!(path), ">", parts: 2)
               inner = rest |> String.trim() |> String.trim_trailing("</svg>") |> String.trim()

               {name, %{inner: inner, view_box: view_box, paint: paint}}
             end)

  # The drawn set has no files. Each grid is its own geometry (A.8.5).
  @ours (for {name, glyph, box} <- Icons.drawn(), into: %{} do
           grid = if box == 24, do: "24/outline", else: "#{box}/solid"
           {view_box, paint} = Map.fetch!(Icons.paint(), grid)

           {name, %{inner: Glyphs.paths(glyph, box), view_box: view_box, paint: paint}}
         end)

  @glyphs Map.merge(@vendored, @ours)

  @names @glyphs |> Map.keys() |> Enum.sort()

  # A.8.9: a glyph pointing along the line of text turns round with it, in every band.
  @mirrored MapSet.new(
              for glyph <- Icons.mirrored(),
                  {suffix, _band} <- Icons.bands(),
                  do: "hero-" <> glyph <> suffix
            )

  @doc """
  Every glyph name a template may write.
  """
  @spec names() :: [String.t()]
  def names, do: @names

  @doc """
  Renders a glyph at the size its own grid is drawn for.

  ## Examples

      <.icon name="hero-x-mark-mini" />
      <.icon name="hero-arrow-path-micro" class="ms-1 motion-safe:animate-spin" />
      <.icon name="hero-play" size={96} />
  """
  attr :name, :string, required: true, values: @names
  attr :size, :integer, default: nil, values: [nil, 80, 96]
  attr :class, :any, default: nil
  attr :rest, :global

  def icon(assigns) do
    assigns =
      assign(assigns,
        glyph: Map.fetch!(@glyphs, assigns.name),
        dimension: dimension(assigns.name, assigns.size)
      )

    assigns = assign(assigns, :mirrored?, MapSet.member?(@mirrored, assigns.name))

    ~H"""
    <svg
      class={[@dimension, @mirrored? && "rtl:-scale-x-100", @class]}
      viewBox={@glyph.view_box}
      xmlns="http://www.w3.org/2000/svg"
      aria-hidden="true"
      {@glyph.paint}
      {@rest}
    >
      {Phoenix.HTML.raw(@glyph.inner)}
    </svg>
    """
  end

  # The band the name selects, by its suffix. Longest suffix first, since a bare name is
  # the 24 outline and every other band adds to it.
  defp dimension(name, nil) do
    {_suffix, {_grid, size}} =
      Icons.bands()
      |> Enum.sort_by(fn {suffix, _band} -> -String.length(suffix) end)
      |> Enum.find(fn {suffix, _band} -> String.ends_with?(name, suffix) end)

    size
  end

  defp dimension(name, large) when large in [80, 96] do
    if dimension(name, nil) != "size-6" do
      raise ArgumentError,
            "#{name} is a small grid and does not reach #{large}px (A.8.2): " <>
              "the television takes the 24 outline, which is the name without a suffix"
    end

    if large == 80, do: "size-20", else: "size-24"
  end
end
