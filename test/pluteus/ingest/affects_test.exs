defmodule Pluteus.Ingest.AffectsTest do
  @moduledoc """
  What a finding is about, brought back to something a person can recognise and open.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Affects
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  @t0 ~U[2026-09-18 12:00:00.000000Z]

  setup do
    _system = Principals.system!()
    %{inbox: inbox!()}
  end

  test "a finding about a placed file is about the holding it became", %{inbox: inbox} do
    [placed] = ingest!(inbox, %{"a.flac" => media!(:flac)})
    finding = about(%{acquisition_id: placed.id, stage: :place})

    assert [{:holding, work}] = Affects.of([finding])[finding.id]
    assert work == work_of(placed)
  end

  test "a file that never became a holding is said as it arrived", %{inbox: inbox} do
    drop!(inbox, "loose/a.flac", media!(:flac))
    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    finding = about(%{acquisition_id: id, stage: :identify})

    assert [{:arrived, "loose/a.flac"}] = Affects.of([finding])[finding.id]
  end

  test "a stream analysed inside a container is about the holding that carries it",
       %{inbox: inbox} do
    [film] = ingest!(inbox, %{"movies/Stalker.mkv" => media!(:film)})
    [stream | _rest] = film |> manifestation_of() |> Catalog.addresses_of()

    finding = about(%{input_id: stream.id, stage: :analyse, tool_version_id: tool_version()})

    assert [{:holding, work}] = Affects.of([finding])[finding.id]
    assert work == work_of(film)
  end

  test "a holding since purged is said to be gone, with the file it arrived as",
       %{inbox: inbox} do
    [placed] = ingest!(inbox, %{"gone/a.flac" => media!(:flac)})
    finding = about(%{acquisition_id: placed.id, stage: :place})

    {:ok, recycling} = Lifecycle.recycle(placed.digital_item_id, Principals.system!().id)
    {:ok, _purged} = Lifecycle.purge(recycling, DateTime.utc_now())

    assert [{:arrived, "gone/a.flac"}, {:gone, item}] = Affects.of([finding])[finding.id]
    assert item == placed.digital_item_id
  end

  test "the releases a finding's detail names are what it affects as well", %{inbox: inbox} do
    [one, other] = ingest!(inbox, %{"x/a.flac" => media!(:flac), "y/b.flac" => media!(:flac)})

    finding =
      about(%{
        acquisition_id: one.id,
        stage: :place,
        kind: "companion_describes_several_releases",
        detail: %{"releases" => [manifestation_of(one), manifestation_of(other)]}
      })

    affected = Affects.of([finding])[finding.id]

    assert {:holding, work_of(one)} in affected
    assert {:holding, work_of(other)} in affected
  end

  # An acquisition taken as adopted in a library root: the root is what Affects reads.
  test "a file in a library root is said by its path there, beside the holding it became",
       %{inbox: inbox} do
    [placed, loose] =
      ingest!(inbox, %{
        "An Artist/An Album/01.flac" => media!(:flac),
        "a day out/clip.bin" => "nothing anything recognizes"
      })

    assert placed.digital_item_id
    assert is_nil(loose.digital_item_id)

    Repo.update_all(
      from(a in Pluteus.Ingest.Acquisition, where: a.id in ^[placed.id, loose.id]),
      set: [root: "music", mtime: 0]
    )

    held = about(%{acquisition_id: placed.id, stage: :acquire, kind: "library_file_removed"})
    unheld = about(%{acquisition_id: loose.id, stage: :identify})

    affected = Affects.of([held, unheld])

    assert [{:in_library, "music", "An Artist/An Album/01.flac"}, {:holding, work}] =
             affected[held.id]

    assert work == work_of(placed)
    assert [{:in_library, "music", "a day out/clip.bin"}] = affected[unheld.id]
  end

  test "a file in a library root nothing has recorded yet is said by its path there" do
    finding =
      about(%{location: "library:music:An Artist/An Album/02.flac", stage: :acquire})

    assert [{:in_library, "music", "An Artist/An Album/02.flac"}] =
             Affects.of([finding])[finding.id]
  end

  test "bytes no record accounts for, a corpus and an artist are said as themselves" do
    bytes = about(%{location: "a6/89/#{Ecto.UUID.generate()}", stage: :acquire})
    corpus = about(%{corpus: "musicbrainz", stage: :corpus})
    artist_id = Ecto.UUID.generate()
    artist = about(%{musicbrainz_id: artist_id, stage: :credit})

    affected = Affects.of([bytes, corpus, artist])

    assert [{:bytes, _location}] = affected[bytes.id]
    assert [{:corpus, "musicbrainz"}] = affected[corpus.id]
    assert [{:artist, ^artist_id}] = affected[artist.id]
  end

  defp about(subject) do
    Ingest.record_finding(Map.merge(%{kind: "crashed", permanent: false, detail: %{}}, subject))
  end

  defp tool_version do
    {:ok, version} = Pluteus.Annotations.record_tool_version("a tool", "1")
    version.id
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)
    ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

  defp work_of(acquisition), do: Catalog.work_of(acquisition.digital_item_id)
end
