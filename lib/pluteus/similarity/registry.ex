defmodule Pluteus.Similarity.Registry do
  @moduledoc "The similarity values the registry holds."

  alias Pluteus.Registry

  @source "similarity"

  @type group :: %{weight: float(), scale: :linear | :logarithmic, measures: [String.t()]}

  @doc "The measures of a tool's that make up how a song sounds, in weighted groups."
  @spec layout(String.t()) :: [group()]
  def layout(tool) do
    for group <- stored_layout(tool) do
      %{
        weight: Map.fetch!(group, "weight"),
        scale: scale(Map.fetch!(group, "scale")),
        measures: Map.fetch!(group, "measures")
      }
    end
  end

  @doc "The layout as the registry writes it."
  @spec stored_layout(String.t()) :: [map()]
  def stored_layout(tool), do: "sound" |> fetch() |> Map.fetch!(tool)

  defp scale("linear"), do: :linear
  defp scale("logarithmic"), do: :logarithmic

  @doc "The most components a set of songs is fitted to."
  @spec most_components() :: pos_integer()
  def most_components, do: Map.fetch!(fetch("components"), "most")

  @doc "How far apart groups of songs stand before they are separate components, from 0 to 1."
  @spec separation() :: float()
  def separation, do: Map.fetch!(fetch("components"), "separation")

  @doc "How many songs' worth of the library's own spread steadies the spread of a component."
  @spec steadying() :: pos_integer()
  def steadying, do: Map.fetch!(fetch("components"), "steadying")

  @doc "How similar two songs are before they are one song held twice."
  @spec same_song(:under_one_name | :under_any_name) :: float()
  def same_song(named), do: Map.fetch!(fetch("same_song"), Atom.to_string(named))

  @doc "The most of a list of similar songs that may be by one artist, as a proportion."
  @spec artist_share() :: float()
  def artist_share, do: Map.fetch!(fetch("radio"), "artist_share")

  defp fetch(key), do: Map.fetch!(Registry.read(@source), key)
end
