defmodule PluteusWeb.Icon do
  @moduledoc "The glyph, drawn inline from the vendored set."

  use Phoenix.Component

  alias Pluteus.Design.Glyphs
  alias Pluteus.Design.Icons

  @paths (for {suffix, {grid, _dimension}} <- Icons.bands(),
              path <- Path.wildcard(Path.join([Icons.root(), grid, "*.svg"])) do
            {"hero-" <> Path.basename(path, ".svg") <> suffix, path, grid}
          end)

  for {_name, path, _grid} <- @paths do
    @external_resource path
  end

  @external_resource Path.join(Icons.root(), "SOURCES.json")

  @vendored (for {name, path, grid} <- @paths, into: %{} do
               {view_box, paint} = Map.fetch!(Icons.paint(), grid)
               [_opening, rest] = String.split(File.read!(path), ">", parts: 2)
               inner = rest |> String.trim() |> String.trim_trailing("</svg>") |> String.trim()

               {name, %{inner: inner, view_box: view_box, paint: paint}}
             end)

  @ours (for {name, glyph, box} <- Icons.drawn(), into: %{} do
           grid = if box == 24, do: "24/outline", else: "#{box}/solid"
           {view_box, paint} = Map.fetch!(Icons.paint(), grid)

           {name, %{inner: Glyphs.paths(glyph, box), view_box: view_box, paint: paint}}
         end)

  @glyphs Map.merge(@vendored, @ours)

  @names @glyphs |> Map.keys() |> Enum.sort()

  @mirrored MapSet.new(
              for glyph <- Icons.mirrored(),
                  {suffix, _band} <- Icons.bands(),
                  do: "hero-" <> glyph <> suffix
            )

  @doc "Every glyph name a template may write."
  @spec names() :: [String.t()]
  def names, do: @names

  @doc "Renders a glyph at the size its own grid is drawn for."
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

  defp dimension(name, nil) do
    {_suffix, {_grid, size}} =
      Icons.bands()
      |> Enum.sort_by(fn {suffix, _band} -> -String.length(suffix) end)
      |> Enum.find(fn {suffix, _band} -> String.ends_with?(name, suffix) end)

    size
  end

  defp dimension(name, large) when large in [80, 96] do
    if dimension(name, nil) != "size-[1.5rem]" do
      raise ArgumentError,
            "#{name} is a small grid and does not reach #{large}px (A.8.2): " <>
              "the television takes the 24 outline, which is the name without a suffix"
    end

    if large == 80, do: "size-[5rem]", else: "size-[6rem]"
  end
end
