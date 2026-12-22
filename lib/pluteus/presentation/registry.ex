defmodule Pluteus.Presentation.Registry do
  @moduledoc "The presentation profiles: image widths, aspect ratios, tiling, frames and waveforms."

  alias Pluteus.Registry

  @source "presentation"

  @doc "Every image profile, from the narrowest width to the widest."
  @spec image_profiles() :: [map()]
  def image_profiles, do: Enum.sort_by(registry()["image_profiles"], & &1["width"])

  @doc "Every profile name the deployment serves, across all families."
  @spec profile_names() :: [String.t()]
  def profile_names, do: Enum.map(profiles(), & &1["name"])

  @doc "Every profile the deployment serves, across all families."
  @spec profiles() :: [map()]
  def profiles do
    image_profiles() ++
      [placeholder_profile(), tiling(), trickplay(), key_frame(), waveform_overview()] ++
      waveform_detail() ++ text_profiles() ++ [text_track()]
  end

  @doc "The profile a name refers to, or `:error` where the name is not a profile."
  @spec profile(String.t()) :: {:ok, map()} | :error
  def profile(name) do
    case Enum.find(profiles(), &(&1["name"] == name)) do
      nil -> :error
      found -> {:ok, found}
    end
  end

  @doc "The image profile an OpenSubsonic size maps to."
  @spec image_profile_for_size(pos_integer() | nil) :: map()
  def image_profile_for_size(nil), do: default_image_profile()

  def image_profile_for_size(size) when is_integer(size) and size > 0 do
    profiles = image_profiles()

    Enum.find(profiles, List.last(profiles), &(&1["width"] >= size))
  end

  @spec default_image_profile() :: map()
  def default_image_profile do
    name = registry()["default_image_profile"]
    Enum.find(image_profiles(), &(&1["name"] == name)) || raise_unnamed("default_image_profile")
  end

  @doc "The low-fidelity loading profile, computed from the image's own pixels."
  @spec placeholder_profile() :: map()
  def placeholder_profile, do: fetch("placeholder_profile")

  @doc "The aspect ratio a surface reserves for a category before a probe has run."
  @spec assumed_aspect_ratio(String.t()) :: float() | nil
  def assumed_aspect_ratio(category), do: Map.fetch!(fetch("assumed_aspect_ratio"), category)

  @doc "Every category the registry names a ratio for."
  @spec categories_with_ratio() :: [String.t()]
  def categories_with_ratio do
    for {category, ratio} <- fetch("assumed_aspect_ratio"), ratio != nil, do: category
  end

  @doc "The pixel count above which a scan is tiled, and the tile geometry."
  @spec tiling() :: map()
  def tiling, do: fetch("tiling")

  @spec trickplay() :: map()
  def trickplay, do: fetch("trickplay")

  @doc "Where in a moving image the poster frame is taken."
  @spec key_frame() :: map()
  def key_frame, do: fetch("key_frame")

  @doc "The overview waveform."
  @spec waveform_overview() :: map()
  def waveform_overview, do: Map.fetch!(fetch("waveform_profiles"), "overview")

  @doc "The detail waveforms, generated on demand."
  @spec waveform_detail() :: [map()]
  def waveform_detail, do: Map.fetch!(fetch("waveform_profiles"), "detail")

  @spec text_profiles() :: [map()]
  def text_profiles, do: fetch("text_profiles")

  @doc "One subtitle track as WebVTT."
  @spec text_track() :: map()
  def text_track, do: fetch("text_track")

  @doc """
  How far each letter advances, as a proportion of the type size, and how far any letter
  not listed does.
  """
  @spec letter_widths() :: %{letters: %{String.t() => float()}, any_other: float()}
  def letter_widths do
    %{"widths" => widths, "any_other" => other} = fetch("letter_widths")

    %{
      letters:
        for(
          {width, letters} <- widths,
          letter <- String.graphemes(letters),
          into: %{},
          do: {letter, String.to_integer(width) / 1_000}
        ),
      any_other: other / 1_000
    }
  end

  @doc "The most characters a page of plain text holds."
  @spec plain_text_page() :: pos_integer()
  def plain_text_page, do: Map.fetch!(fetch("plain_text_page"), "characters")

  @doc "The profiles generated at ingest."
  @spec generated_at_ingest() :: [String.t()]
  def generated_at_ingest, do: fetch("generated_at_ingest")

  defp fetch(key), do: Map.fetch!(registry(), key)

  defp raise_unnamed(key),
    do: raise(KeyError, "#{key} names a profile the registry does not hold")

  defp registry, do: Registry.read(@source)
end
