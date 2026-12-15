defmodule Pluteus.Ingest.RestateTest do
  @moduledoc """
  Recording again what the documents beside a file state, and correcting what placement
  read from what was recorded before (spec-04 §6.3).
  """

  use Pluteus.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.TimeSpanKey
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  setup do
    show = "Show #{System.unique_integer([:positive])}"
    %{inbox: inbox!(), season: "#{unique_prefix()}/tv/#{show}/Season 1"}
  end

  defp filed!(inbox, files),
    do: for({path, bytes} <- files, do: drop!(inbox, path, bytes))

  defp only!(path) do
    [acquisition] = Ingest.acquisitions_from(path)
    acquisition
  end

  defp forget!(document) do
    {:ok, _} = Lifecycle.recycle(only!(document).digital_item_id, Principals.system!().id)
  end

  defp restated(inbox, path) do
    acquisition = only!(path)
    {:ok, %{fields: fields}} = Sidecar.evidence(inbox, path)
    Place.restate(acquisition, fields)
  end

  defp names_of(acquisition) do
    held = held_by(acquisition)

    Repo.all(
      from n in Nomen, where: n.res_id in ^held and is_nil(n.scheme), select: n.nomen_string
    )
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp misread!(%Acquisition{id: id} = acquisition, tags, name, misread_name) do
    held = held_by(acquisition)
    Repo.update_all(from(a in Acquisition, where: a.id == ^id), set: [container_tags: tags])

    Repo.update_all(
      from(n in Nomen, where: n.res_id in ^held and n.nomen_string == ^name),
      set: [nomen_string: misread_name]
    )
  end

  defp held_by(%Acquisition{digital_item_id: item}) do
    manifestation = Repo.get!(DigitalItem, item).manifestation_id
    expressions = Catalog.expressions_in(manifestation)
    [manifestation | Enum.map(expressions, & &1.id) ++ Enum.map(expressions, & &1.work_id)]
  end

  defp dated?(%Acquisition{digital_item_id: item}, date) do
    manifestation = Repo.get!(DigitalItem, item).manifestation_id

    Repo.get!(TimeSpanKey, date).time_span_id in Catalog.associated(
      manifestation,
      "time-of-publication-or-manufacture"
    )
  end

  test "a placed holding loses the name and the date of a document that no longer speaks for it",
       %{inbox: inbox, season: season} do
    episode = "#{season}/Pinwheel - 1x02.mkv"
    document = "#{season}/episode.nfo"

    filed!(inbox, %{
      episode => media!(:film, audio: [{"eng", "aac", nil}]),
      document =>
        "<episodedetails><title>The Pilot</title><aired>1977-12-01</aired></episodedetails>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    place_all!(inbox)

    assert "The Pilot" in names_of(only!(episode))
    assert dated?(only!(episode), "1977-12-01")

    forget!(document)

    assert restated(inbox, episode) == :restated
    assert names_of(only!(episode)) == ["Pinwheel - 1x02", "Pinwheel - 1x02 (eng)"]
    refute dated?(only!(episode), "1977-12-01")
    assert only!(episode).container_tags == %{}

    assert restated(inbox, episode) == :unchanged
  end

  test "a holding the new evidence would place elsewhere is not restated",
       %{inbox: inbox, season: season} do
    episode = "#{season}/Pinwheel - 1x02.mkv"
    document = "#{season}/episode.nfo"

    filed!(inbox, %{
      episode => media!(:film, audio: [{"eng", "aac", nil}]),
      document =>
        "<episodedetails><title>The Pilot</title><season>1</season><episode>1</episode>" <>
          "</episodedetails>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    place_all!(inbox)
    forget!(document)

    assert_raise ArgumentError, ~r/placed differently in serial/, fn ->
      restated(inbox, episode)
    end

    assert only!(episode).container_tags["title"] == "The Pilot"
  end

  test "a file beside an album document is named for itself and not for the album",
       %{inbox: inbox} do
    folder = "#{unique_prefix()}/Recovery"
    notes = "#{folder}/About_album"

    filed!(inbox, %{
      notes => "Recorded in 2010.",
      "#{folder}/01.flac" => media!(:flac, tags: %{"title" => "Cold Wind Blows"}),
      "#{folder}/album.nfo" => "<album><title>Recovery</title></album>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    place_all!(inbox)

    placed = only!(notes)
    assert placed.container_tags == %{"album" => "Recovery"}
    assert names_of(placed) == ["About_album"]

    misread!(placed, %{"title" => "Recovery"}, "About_album", "Recovery")
    assert names_of(only!(notes)) == ["Recovery"]

    assert restated(inbox, notes) == :restated
    assert only!(notes).container_tags == %{"album" => "Recovery"}
    assert names_of(only!(notes)) == ["About_album"]
  end

  test "a file held back by a number another document gave it is placed once that is gone",
       %{inbox: inbox, season: season} do
    first = "#{season}/Pinwheel - 1x01.mkv"
    eighth = "#{season}/Pinwheel - 1x08.mkv"
    numbered = "<episodedetails><title>The Pilot</title><season>1</season><episode>1</episode>"

    filed!(inbox, %{
      first => media!(:film, audio: [{"eng", "aac", nil}]),
      "#{season}/Pinwheel - 1x01.nfo" => numbered <> "</episodedetails>",
      eighth => media!(:film, audio: [{"eng", "aac", nil}], duration: 2),
      "#{season}/Pinwheel - 1x08.nfo" => numbered <> "</episodedetails>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    Place.place_due(inbox)

    held = only!(eighth)
    assert held.state == :identified

    assert [%Finding{kind: "position_taken"}] =
             Repo.all(
               from f in Finding, where: f.acquisition_id == ^held.id and is_nil(f.cleared_at)
             )

    forget!("#{season}/Pinwheel - 1x08.nfo")

    assert restated(inbox, eighth) == :restated

    refute Repo.exists?(
             from f in Finding, where: f.acquisition_id == ^held.id and is_nil(f.cleared_at)
           )

    Place.place_due(inbox)

    assert only!(eighth).state == :placed
    assert names_of(only!(eighth)) == ["Pinwheel - 1x08", "Pinwheel - 1x08 (eng)"]
  end
end
