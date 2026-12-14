defmodule Pluteus.SimilarityFixtures do
  @moduledoc """
  Songs on live albums whose measurements a test chooses.
  """

  import Pluteus.IngestFixtures

  alias Pluteus.Annotations
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Repo
  alias Pluteus.Similarity.Index
  alias Pluteus.Similarity.Registry
  alias Pluteus.Similarity.Vector

  @tool "pluteus-native"

  @doc """
  Places one album for each artist given, holding the titles given, and answers with each
  song's track by its title. The titles are all different.
  """
  @spec songs!(%{String.t() => [String.t()]}) :: %{String.t() => Ecto.UUID.t()}
  def songs!(by_artist) do
    inbox = inbox!()
    library = "similar #{System.unique_integer([:positive])}"

    for {artist, titles} <- by_artist, {title, number} <- Enum.with_index(titles, 1) do
      tags = %{
        "album" => "#{artist} #{library}",
        "album_artist" => "#{artist} #{library}",
        "artist" => "#{artist} #{library}",
        "title" => title,
        "track" => "#{number}"
      }

      drop!(inbox, "#{library}/#{artist}/#{title}.flac", media!(:flac, tags: tags))
    end

    acquired = inbox |> acquire_settled!(~U[2026-09-18 12:00:00.000000Z]) |> acquired()
    place_all!(inbox)

    Map.new(acquired, fn id ->
      acquisition = Ingest.get_acquisition!(id)
      track_id = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
      {Path.basename(acquisition.inbox_path, ".flac"), track_id}
    end)
  end

  @doc """
  Puts the songs given in an index of two measures, each in the direction given in degrees,
  so that how far apart two sound is the angle between them.
  """
  @spec sounding!(%{Ecto.UUID.t() => number()}) :: :ok
  def sounding!(angles) do
    {:ok, version} = Annotations.record_tool_version(@tool, "1")

    Repo.insert!(%Index{
      tool_version_id: version.id,
      layout: [],
      spread: [0.5, 0.5],
      songs: map_size(angles),
      measured: map_size(angles),
      latest_at: DateTime.utc_now()
    })

    for {track_id, degrees} <- angles, radians = degrees * :math.pi() / 180 do
      Repo.insert!(%Vector{
        tool_version_id: version.id,
        track_id: track_id,
        vector: Pgvector.new([:math.cos(radians), :math.sin(radians)])
      })
    end

    :ok
  end

  @doc """
  Records a song's measurements: every measure alike for every song, but for those given,
  which are that much more or less.
  """
  @spec measured!(Ecto.UUID.t(), %{String.t() => number()}, String.t()) :: :ok
  def measured!(track_id, departing, version \\ "1"),
    do: body!(track_id, body(departing), version)

  @doc """
  Records a body as a song's measurements, whatever it holds.
  """
  @spec body!(Ecto.UUID.t(), map(), String.t()) :: :ok
  def body!(track_id, body, version \\ "1") do
    {:ok, derivation} =
      Annotations.record_derivation(%{
        tool: @tool,
        version: version,
        input_id: track_id,
        parameters: %{},
        derived_at: DateTime.utc_now()
      })

    {:ok, _annotation} =
      Annotations.annotate(%{
        target_id: track_id,
        body_type: "measurements",
        body: body,
        derivation_id: derivation.id
      })

    :ok
  end

  @doc """
  A body holding every measure of the layout, each at 100 but for those given.
  """
  @spec body(%{String.t() => number()}) :: map()
  def body(departing) do
    for %{measures: names} <- Registry.layout(@tool), name <- names, into: %{} do
      {name, 100.0 + Map.get(departing, name, 0.0)}
    end
  end
end
