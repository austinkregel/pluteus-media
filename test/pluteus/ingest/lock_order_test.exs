defmodule Pluteus.Ingest.LockOrderTest do
  @moduledoc """
  The order a placement takes the rows that two placements contend for (spec-04 §6.1).

  Two placements contend on the grouping key, the artist keys their credits name, the
  time-span key for the date their containers state, and the issuer key for the label a
  release names. Taking them in one order makes them queue. Taking them in two orders can
  deadlock. The order applies across every placement in one transaction, which holds the
  rows each has taken.

  Not async: the assertions capture every query the repo runs, so a concurrent test's
  queries would be captured too.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.ReleaseKey
  alias Pluteus.Ingest.Streams

  @t0 ~U[2026-09-18 12:00:00.000000Z]

  setup do
    %{inbox: inbox!()}
  end

  test "a release key is held before any artist key is taken", %{inbox: inbox} do
    acquisition = identified_track(inbox)

    # A key whose release has gone is taken over by a new release. This is the path on
    # which a placement creates a release while the key row already exists.
    {:ok, key} = Place.release_key(acquisition, Streams.tags(acquisition.probe))
    now = DateTime.utc_now()
    {1, _} = Repo.insert_all(ReleaseKey, [%{key: key, inserted_at: now, updated_at: now}])

    queries = queries_during(fn -> Place.place_due(inbox) end)

    held = Enum.find_index(queries, &(&1 =~ "release_keys" and &1 =~ "FOR UPDATE"))
    artist = Enum.find_index(queries, &(&1 =~ "artist_keys"))

    assert held, "the release key was never locked"
    assert artist, "no artist key was taken, so this asserts nothing"
    assert held < artist, "the artist key was taken before the release key was held"
  end

  test "a time-span key is held before any artist key is taken", %{inbox: inbox} do
    drop!(inbox, "ESP/01.flac", media!(:flac, tags: dated_track()))

    inbox |> acquire_settled!(@t0) |> acquired()

    queries = queries_during(fn -> Place.place_due(inbox) end)

    held = Enum.find_index(queries, &(&1 =~ "time_span_keys" and &1 =~ "FOR UPDATE"))
    artist = Enum.find_index(queries, &(&1 =~ "artist_keys"))

    assert held, "the time-span key was never locked"
    assert artist, "no artist key was taken, so this asserts nothing"
    assert held < artist, "the artist key was taken before the time-span key was held"
  end

  test "an issuer key is held after the time-span key and before the release and artist keys",
       %{inbox: inbox} do
    drop!(inbox, "ESP/01.flac", media!(:flac, tags: Map.put(dated_track(), "label", "Columbia")))

    inbox |> acquire_settled!(@t0) |> acquired()

    queries = queries_during(fn -> Place.place_due(inbox) end)

    locked = fn table -> Enum.find_index(queries, &(&1 =~ table and &1 =~ "FOR UPDATE")) end
    span = locked.("time_span_keys")
    issuer = locked.("issuer_keys")
    release = locked.("release_keys")
    artist = Enum.find_index(queries, &(&1 =~ "artist_keys"))

    assert issuer, "the issuer key was never locked"
    assert span < issuer, "the issuer key was held before the time-span key"
    assert issuer < release, "the release key was held before the issuer key"
    assert issuer < artist, "an artist key was taken before the issuer key was held"
  end

  test "an artist key is held from the read rather than from the write" do
    # An insert that conflicts takes no lock, so the read holds the key.
    queries = queries_during(fn -> Credits.artist_for("Bill Evans", nil) end)

    assert Enum.any?(queries, &(&1 =~ "artist_keys" and &1 =~ "FOR UPDATE"))
  end

  defp dated_track do
    %{
      "album" => "E.S.P.",
      "album_artist" => "Miles Davis",
      "track" => "1",
      "date" => "1965"
    }
  end

  defp identified_track(inbox) do
    drop!(
      inbox,
      "KoB/01.flac",
      media!(:flac,
        tags: %{"album" => "Kind of Blue", "album_artist" => "Miles Davis", "track" => "1"}
      )
    )

    [id] = inbox |> acquire_settled!(@t0) |> acquired()

    Ingest.get_acquisition!(id)
  end
end
