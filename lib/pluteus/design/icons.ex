defmodule Pluteus.Design.Icons do
  @moduledoc "The vendored glyph set: where it lives, what it holds, and how each grid is drawn."

  alias Pluteus.Design.Glyphs

  @version "2.2.0"

  @doc "The Heroicons release pinned."
  @spec version() :: String.t()
  def version, do: @version

  @doc "Where the vendored drawings live."
  @spec root() :: Path.t()
  def root, do: Application.app_dir(:pluteus, "priv/icons/heroicons")

  @doc "The name suffix that selects each grid, and the size that grid is drawn for."
  @spec bands() :: %{String.t() => {String.t(), String.t()}}
  def bands do
    %{
      "-micro" => {"16/solid", "size-[1rem]"},
      "-mini" => {"20/solid", "size-[1.25rem]"},
      "" => {"24/outline", "size-[1.5rem]"}
    }
  end

  @doc "The viewBox and the paint each grid is drawn with."
  @spec paint() :: %{String.t() => {String.t(), [{String.t(), String.t()}]}}
  def paint do
    %{
      "16/solid" => {"0 0 16 16", [{"fill", "currentColor"}]},
      "20/solid" => {"0 0 20 20", [{"fill", "currentColor"}]},
      "24/outline" =>
        {"0 0 24 24", [{"fill", "none"}, {"stroke", "currentColor"}, {"stroke-width", "1.5"}]}
    }
  end

  @doc "The glyphs this deployment names."
  @spec inventory() :: [String.t()]
  def inventory do
    category() ++ modes() ++ transport() ++ controls() ++ findings() ++ questions()
  end

  defp findings, do: ~w(square-2-stack link)

  defp questions, do: ~w(question-mark-circle)

  defp category,
    do: ~w(film tv video-camera microphone photo document-text book-open)

  defp modes,
    do: ~w(plus user map-pin clock rectangle-stack squares-2x2 exclamation-triangle
           chevron-up-down magnifying-glass)

  defp transport, do: ~w(play pause queue-list speaker-wave speaker-x-mark)

  defp controls,
    do: ~w(arrow-path exclamation-circle information-circle x-mark bars-3 bars-arrow-down
           shield-check check-circle chevron-left chevron-right chevron-up chevron-down
           minus user-circle)

  @doc "The glyphs drawn mirrored in a right-to-left document."
  @spec mirrored() :: [String.t()]
  def mirrored, do: ~w(chevron-left chevron-right)

  @doc "Every vendored name, and the drawing each one resolves to."
  @spec drawings() :: [{String.t(), Path.t(), String.t()}]
  def drawings do
    for glyph <- inventory(), {suffix, {grid, _dimension}} <- bands() do
      {"hero-#{glyph}#{suffix}", Path.join([root(), grid, "#{glyph}.svg"]), grid}
    end
  end

  @doc "Every drawn name, and the grid box each one is drawn in."
  @spec drawn() :: [{String.t(), String.t(), pos_integer()}]
  def drawn do
    for glyph <- Glyphs.names(), {suffix, {grid, _dimension}} <- bands() do
      {"#{glyph}#{suffix}", glyph, box(grid)}
    end
  end

  @doc "The grid box a grid is drawn in: 16, 20 or 24."
  @spec box(String.t()) :: pos_integer()
  def box(grid), do: grid |> String.split("/") |> List.first() |> String.to_integer()

  @doc "Every glyph name a template may write, vendored and drawn."
  @spec names() :: [String.t()]
  def names do
    vendored = Enum.map(drawings(), fn {name, _path, _grid} -> name end)
    ours = Enum.map(drawn(), fn {name, _glyph, _box} -> name end)

    Enum.sort(vendored ++ ours)
  end
end
