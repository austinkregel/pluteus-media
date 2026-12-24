defmodule PluteusWeb.Surfaces.Reading do
  @moduledoc "How long-form text is set, and the controls a person sets it with."

  use PluteusWeb, :html

  alias Pluteus.Preferences.Registry, as: Preferences
  alias PluteusWeb.Settings

  @prefix "reading_"

  @doc "The properties, in the order they are offered."
  @spec keys() :: [String.t()]
  def keys, do: Settings.keys(:reading)

  @doc "The declarations long-form text is set with."
  @spec prose_style(%{String.t() => String.t()}, String.t(), :set | :flowing) :: String.t()
  def prose_style(held, text, lines) do
    Enum.map_join(
      [
        {"font-family", "var(--font-#{family(held["reading_face"])})"},
        {"font-size", "calc(var(--sys-type-reading) * #{proportion(held["reading_size"])})"},
        {"line-height", held["reading_line_height"]},
        {"max-width", measure(held, text, lines)},
        {"letter-spacing", "#{held["reading_letter_spacing"]}em"},
        {"word-spacing", "#{held["reading_word_spacing"]}em"},
        {"text-align", alignment(held["reading_alignment"])},
        {"hyphens", hyphens(held["reading_hyphenation"])}
      ],
      " ",
      fn {property, value} -> "#{property}: #{value};" end
    )
  end

  @doc "The theme the text is read in, or nil where it follows the interface."
  @spec theme(%{String.t() => String.t()}) :: String.t() | nil
  def theme(held), do: reading_theme(held["reading_theme"])

  defp reading_theme("interface"), do: nil
  defp reading_theme("dark"), do: "dark"
  defp reading_theme("light"), do: "light"

  defp measure(held, _text, :flowing), do: "#{held["reading_measure"]}ch"

  defp measure(held, text, :set) do
    chosen = String.to_integer(held["reading_measure"])
    %{"maximum" => longest_offered} = Preferences.domain("reading_measure")

    line =
      text
      |> String.split("\n")
      |> Enum.filter(&(String.length(&1) <= longest_offered))
      |> Enum.max_by(&String.length/1, fn -> "" end)

    characters = String.length(line)

    if characters > chosen do
      spaces = length(String.split(line, " ")) - 1

      "calc(#{characters}ch + #{characters} * #{held["reading_letter_spacing"]}em + " <>
        "#{spaces} * #{held["reading_word_spacing"]}em)"
    else
      "#{chosen}ch"
    end
  end

  defp family("sans"), do: "sans"
  defp family("serif"), do: "serif"
  defp family("mono"), do: "mono"

  defp alignment("start"), do: "start"
  defp alignment("justify"), do: "justify"

  defp hyphens("on"), do: "auto"
  defp hyphens("off"), do: "none"

  defp proportion(percent) do
    {number, ""} = Float.parse(percent)

    "#{number / 100}"
  end

  @doc "The reading controls, closed until opened."
  attr :held, :map, required: true

  def preferences(assigns) do
    assigns = assigns |> assign(:keys, keys()) |> assign(:prefix, @prefix)

    ~H"""
    <details
      id="reading-preferences"
      class={[
        "shrink-0",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <summary class={[
        "min-h-control-height flex cursor-pointer items-center gap-3 px-4 sm:px-6",
        "text-body-md text-on-surface-muted hover:bg-fill-subtle-strong",
        "list-none [&::-webkit-details-marker]:hidden"
      ]}>
        <.icon name="hero-bars-3-mini" />
        <span>Reading preferences</span>
      </summary>

      <div class="grid gap-4 px-4 pb-4 sm:grid-cols-2 sm:px-6 lg:grid-cols-3">
        <Settings.control
          :for={key <- @keys}
          key={key}
          value={@held[key]}
          prefix={@prefix}
          face={@held["reading_face"]}
        />
      </div>
    </details>
    """
  end
end
