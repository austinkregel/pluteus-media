defmodule PluteusWeb.Outline do
  @moduledoc "The rail's outline glyphs, stroked on a 24 grid."

  use Phoenix.Component

  @paths %{
    "home" => "M3 11l9-7 9 7 M5 10v10h14V10 M10 20v-6h4v6",
    "continue" => "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M10 9l5 3-5 3z",
    "film" => "M4 5h16v14H4z M8 5v14 M16 5v14 M4 9h4 M4 15h4 M16 9h4 M16 15h4",
    "television" => "M3 6h18v11H3z M8 21h8 M12 17v4",
    "series" => "M3 8h18v10H3z M6 5h12 M9 21h6",
    "home-video" => "M3 7h12v10H3z M15 11l6-3v8l-6-3",
    "music-video" =>
      "M3 5h18v14H3z M12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M12 13a1 1 0 1 0 0-2 1 1 0 0 0 0 2z",
    "extra" =>
      "M4.5 10.5h15a1.5 1.5 0 0 1 1.5 1.5v7a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 19v-7a1.5 1.5 0 0 1 1.5-1.5z M4.102 6.054L19.102 1.929A1.5 1.5 0 0 1 19.898 4.821L4.898 8.946A1.5 1.5 0 0 1 4.102 6.054z",
    "music" =>
      "M9 18V6l11-2v12 M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0z M20 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z",
    "recording" =>
      "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 13.5a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3z M17 12a5 5 0 0 0-5-5",
    "audiobook" => "M4 14v-2a8 8 0 0 1 16 0v2 M4 14h3v6H4z M17 14h3v6h-3z",
    "podcast" =>
      "M12 12a2 2 0 1 0 0-4 2 2 0 0 0 0 4z M8.5 13.5a5 5 0 0 1 0-7 M15.5 6.5a5 5 0 0 1 0 7 M5.6 16.4a9 9 0 0 1 0-12.8 M18.4 3.6a9 9 0 0 1 0 12.8 M12 12v9",
    "podcast-episode" =>
      "M12 15a3 3 0 0 0 3-3V6a3 3 0 0 0-6 0v6a3 3 0 0 0 3 3z M6 11a6 6 0 0 0 12 0 M12 17v4 M9 21h6",
    "ebook" => "M12 6c-2-1.5-5-2-8-2v14c3 0 6 .5 8 2 2-1.5 5-2 8-2V4c-3 0-6 .5-8 2z M12 6v14",
    "document" => "M6 3h8l4 4v14H6z M14 3v4h4 M9 13h6 M9 17h6",
    "photograph" => "M3 5h18v14H3z M3 16l5-5 4 4 3-3 6 6 M15.5 9.5h.01",
    "scan" => "M5 3h14v18H5z M8 8c2-2 3 2 5 0s3 2 3 0 M8 13h8 M8 17h5",
    "comic" => "M5 3h14v18H5z M8 6h8v5H8z M8 14h3v4H8z M13 14h3v4h-3z",
    "comic-series" => "M7 3h13v15 M4 6h13v15H4z M7 10h7 M7 14h7",
    "game" =>
      "M6 9h12a3 3 0 0 1 3 3v2a3 3 0 0 1-5.2 2L14 14h-4l-1.8 2A3 3 0 0 1 3 14v-2a3 3 0 0 1 3-3z M7 11v3 M5.5 12.5h3 M16 12h.01 M18 13.5h.01",
    "people" =>
      "M9 11a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M3 20c0-3 3-5 6-5s6 2 6 5 M16 5a3 3 0 0 1 0 6 M18 15c2 .5 3 2.5 3 5",
    "places" =>
      "M12 21s-7-6-7-11a7 7 0 0 1 14 0c0 5-7 11-7 11z M12 12a2 2 0 1 0 0-4 2 2 0 0 0 0 4z",
    "years" => "M4 6h16v14H4z M4 10h16 M8 3v4 M16 3v4",
    "collections" => "M4 8l8-4 8 4-8 4z M4 12l8 4 8-4 M4 16l8 4 8-4",
    "findings" => "M5 21V4h11l-2 4 2 4H5",
    "account" => "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M4 21c0-4 4-6 8-6s8 2 8 6",
    "presentation" =>
      "M4 6h9 M17 6h3 M4 12h3 M11 12h9 M4 18h11 M19 18h1 M15 4v4 M9 10v4 M17 16v4",
    "notices" => "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 11v5 M12 8h.01",
    "settings" =>
      "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z M12 2v3 M12 19v3 M2 12h3 M19 12h3 M4.9 4.9L7 7 M17 17l2.1 2.1 M4.9 19.1L7 17 M17 7l2.1-2.1",
    "sidebar" => "M4 4h16v16H4z M9 4v16",
    "search" => "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14z M21 21l-5-5",
    "up-down" => "M8 9l4-4 4 4 M8 15l4 4 4-4",
    "dark" => "M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z",
    "light" =>
      "M12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M12 2v2 M12 20v2 M4.9 4.9l1.4 1.4 M17.7 17.7l1.4 1.4 M2 12h2 M20 12h2 M4.9 19.1l1.4-1.4 M17.7 6.3l1.4-1.4",
    "remove" => "M6 6l12 12 M18 6L6 18"
  }

  @names @paths |> Map.keys() |> Enum.sort()

  @sizes %{
    "14" => "size-[0.875rem]",
    "16" => "size-[1rem]",
    "18" => "size-[1.125rem]",
    "20" => "size-[1.25rem]"
  }

  @doc "Every outline glyph name."
  @spec names() :: [String.t()]
  def names, do: @names

  @doc "Renders an outline glyph at one of the rail's sizes."
  attr :name, :string, required: true, values: @names
  attr :size, :string, default: "20", values: Map.keys(@sizes)
  attr :class, :any, default: nil
  attr :rest, :global

  def outline(assigns) do
    assigns =
      assign(assigns, path: Map.fetch!(@paths, assigns.name), dimension: @sizes[assigns.size])

    ~H"""
    <svg
      class={["shrink-0", @dimension, @class]}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
      {@rest}
    >
      <path d={@path} />
    </svg>
    """
  end
end
