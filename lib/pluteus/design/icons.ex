defmodule Pluteus.Design.Icons do
  @moduledoc """
  The vendored glyph set: where it lives, what is in it, and how each grid is drawn
  (Annex A.8).

  `mix icons.vendor` writes the set, `PluteusWeb.Icon` reads it at compile time, and
  `PluteusWeb.Notices` states its licence.

  A.8.1 pins the version exactly. Raising it means editing `version/0` and re-running the
  vendor task.
  """

  alias Pluteus.Design.Glyphs

  @version "2.2.0"

  @doc """
  The Heroicons release A.8.1 pins.
  """
  @spec version() :: String.t()
  def version, do: @version

  @doc """
  Where the vendored drawings live.
  """
  @spec root() :: Path.t()
  def root, do: Application.app_dir(:pluteus, "priv/icons/heroicons")

  @doc """
  A.8.2's ladder: the name suffix that selects each grid, and the size that grid is
  drawn for.

  The suffix selects the grid. The 20 and 16 drawings are separate artwork, not the 24
  reduced.

  `24/solid` is absent. A.8.2 reserves it for a filled treatment at 24 px and above.
  """
  @spec bands() :: %{String.t() => {String.t(), String.t()}}
  def bands do
    %{
      "-micro" => {"16/solid", "size-4"},
      "-mini" => {"20/solid", "size-5"},
      "" => {"24/outline", "size-6"}
    }
  end

  @doc """
  A.8.1's table: the viewBox and the paint each grid is drawn with.

  The component emits these rather than a drawing's own opening tag. The vendor task
  refuses a drawing whose tag disagrees.
  """
  @spec paint() :: %{String.t() => {String.t(), [{String.t(), String.t()}]}}
  def paint do
    %{
      "16/solid" => {"0 0 16 16", [{"fill", "currentColor"}]},
      "20/solid" => {"0 0 20 20", [{"fill", "currentColor"}]},
      "24/outline" =>
        {"0 0 24 24", [{"fill", "none"}, {"stroke", "currentColor"}, {"stroke-width", "1.5"}]}
    }
  end

  @doc """
  The glyphs this deployment names.

  Declared here, not scanned from the templates (A.9.5).

  Grouped by what warrants each name: A.8.6's category table, the modes of §9.2, and the
  controls a surface needs.

  `document-text` and `book-open` carry a second warrant: A.8.6 asks that they be told
  apart at 16 px.

  `previous` and `next` are absent here because they are drawn (A.8.7).
  """
  @spec inventory() :: [String.t()]
  def inventory do
    category() ++ modes() ++ transport() ++ controls() ++ findings() ++ questions()
  end

  # §16.1's two cards: a pair that may be one thing (two stacked squares), and an equation
  # matching made (a link).
  defp findings, do: ~w(square-2-stack link)

  # §8.1's ask-once question, beside the action.
  defp questions, do: ~w(question-mark-circle)

  # A.8.6's category table, wherever it names a base-set glyph rather than a drawn one.
  # The six drawn categories — music recording, music video, audiobook, scan, comic issue
  # and video game — are `Glyphs.names/0`'s.
  defp category,
    do: ~w(film tv video-camera microphone photo document-text book-open)

  # One per mode of §9.2 the base set serves, plus the findings link §16.1 requires on
  # every surface, the switch §14.2 puts beside the principal, and the search §9.5 makes
  # a surface of its own. Continue takes `play`, which the transport also names.
  defp modes,
    do: ~w(plus user map-pin clock rectangle-stack squares-2x2 exclamation-triangle
           chevron-up-down magnifying-glass)

  # §12.3's transport, which requires volume and mute as well as play and pause. The
  # position slider carries no glyph.
  defp transport, do: ~w(play pause queue-list speaker-wave speaker-x-mark)

  # What a control on a surface needs: a notice's two marks, a retry, a dismissal, the
  # sort and density controls, the verified state (§16.2), the pair §17.6's traversal
  # uses, which must be a control rather than a scroll position, the step down a quantity
  # takes beside its slider (§17.5, whose step up is `plus`), and the way to a principal's
  # own account.
  defp controls,
    do: ~w(arrow-path exclamation-circle information-circle x-mark bars-3 bars-arrow-down
           shield-check check-circle chevron-left chevron-right minus user-circle)

  @doc """
  The glyphs drawn mirrored in a right-to-left document (A.8.9): those that point along
  the line of text.

  The traversal pair (§17.6) points the way the words run. The transport's glyphs are not
  mirrored: previous and next, the seek pair and play point along time ([spec-10] §7).
  """
  @spec mirrored() :: [String.t()]
  def mirrored, do: ~w(chevron-left chevron-right)

  @doc """
  Every vendored name, and the drawing each one resolves to.
  """
  @spec drawings() :: [{String.t(), Path.t(), String.t()}]
  def drawings do
    for glyph <- inventory(), {suffix, {grid, _dimension}} <- bands() do
      {"hero-#{glyph}#{suffix}", Path.join([root(), grid, "#{glyph}.svg"]), grid}
    end
  end

  @doc """
  Every drawn name, and the grid box each one is drawn in.

  Vendored names carry a `hero-` prefix (A.8.1). These carry none, as they are the
  household's own.
  """
  @spec drawn() :: [{String.t(), String.t(), pos_integer()}]
  def drawn do
    for glyph <- Glyphs.names(), {suffix, {grid, _dimension}} <- bands() do
      {"#{glyph}#{suffix}", glyph, box(grid)}
    end
  end

  @doc """
  The grid box a grid is drawn in: 16, 20 or 24.
  """
  @spec box(String.t()) :: pos_integer()
  def box(grid), do: grid |> String.split("/") |> List.first() |> String.to_integer()

  @doc """
  Every glyph name a template may write, vendored and drawn.
  """
  @spec names() :: [String.t()]
  def names do
    vendored = Enum.map(drawings(), fn {name, _path, _grid} -> name end)
    ours = Enum.map(drawn(), fn {name, _glyph, _box} -> name end)

    Enum.sort(vendored ++ ours)
  end
end
