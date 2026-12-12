defmodule PluteusWeb.FindingsEquationTest do
  @moduledoc """
  An equation matching performed is reported on the findings surface and undone from it
  ([spec-05] §8.4, criterion 18; [spec-10] §16.1).

  Two tracks of one recording are placed by the real pipeline and equated against a small
  MusicBrainz dump imported the way a real one is.

  Not async: holding a snapshot exchanges the `musicbrainz` schema itself.
  """

  use PluteusWeb.ConnCase, async: false

  import Pluteus.IngestFixtures
  import Pluteus.MusicBrainzFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Corpus
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Music
  alias Pluteus.Principals
  alias Pluteus.Repo

  @t0 ~U[2026-11-07 12:00:00.000000Z]

  @song "8f3471b5-7e6a-48da-86a9-c1c07a0f47ae"
  @album "a1b2c3d4-e5f6-4789-8abc-def012345678"
  @compilation "b2c3d4e5-f6a7-4890-9bcd-ef0123456789"

  setup %{conn: conn} do
    _system = Principals.system!()
    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), "musicbrainz")) end)

    held!(%{
      "recording" => [recording(1, @song, "Song")],
      "release" => [
        release(10, @album, 100, "Album"),
        release(11, @compilation, 101, "Compilation")
      ]
    })

    inbox = inbox!()
    prefix = unique_prefix()

    for {path, album, release, frequency} <- [
          {"album/song.flac", "Album", @album, 440},
          {"compilation/song.flac", "Compilation", @compilation, 660}
        ] do
      tags = %{
        "album" => album,
        "album_artist" => "An artist",
        "track" => "1",
        "musicbrainz_albumid" => release,
        "musicbrainz_trackid" => @song
      }

      drop!(inbox, Path.join(prefix, path), media!(:flac, frequency: frequency, tags: tags))
    end

    ids = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)

    [album, compilation] =
      ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)

    conn =
      conn
      |> through_proxy(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, album: album, compilation: compilation}
  end

  defp expressions(acquisition) do
    acquisition.digital_item_id
    |> then(&Repo.get!(DigitalItem, &1).manifestation_id)
    |> Catalog.expressions_in()
  end

  defp equated! do
    Music.key_due()
    Music.resolve_due()
    Music.apply_due()

    [report] = Enum.filter(Ingest.open_findings(), &(&1.kind == "equated"))

    # Matching attributed its own writes. A deployed page has no actor until it sets one,
    # so the sandbox's member is cleared before the page is opened: a write the page does
    # not attribute is then refused here as it is in a deployment.
    :ok = Pluteus.Actor.set("")

    report
  end

  test "the card says what matching joined, and against what", %{
    conn: conn,
    album: album,
    compilation: compilation
  } do
    report = equated!()
    pair = report.detail["candidate"]

    assert expressions(compilation) == expressions(album)

    {:ok, live, _html} = live(conn, ~p"/findings")

    assert has_element?(live, "#pair-#{pair}", "Joined by matching")
    assert has_element?(live, "#pair-#{pair}", "Matching against the MusicBrainz copy")
    assert has_element?(live, "#pair-#{pair}", "#{isolated("Album")}, track 1")
    assert has_element?(live, "#pair-#{pair}", "#{isolated("Compilation")}, track 1")
    assert has_element?(live, "#pair-#{pair}", "so they are now one recording")
    assert has_element?(live, "#rail-findings", "1 finding")
  end

  test "Seen clears the report and leaves the equation standing", %{
    conn: conn,
    album: album,
    compilation: compilation
  } do
    report = equated!()

    {:ok, live, _html} = live(conn, ~p"/findings")
    html = live |> element("#seen-#{report.detail["candidate"]}") |> render_click()

    assert expressions(compilation) == expressions(album)
    assert Repo.get!(Ingest.Finding, report.id).cleared_at

    # The report has gone from the page. The two files just placed wait for their first
    # check within their interval, which is not late, so nothing else is outstanding.
    refute has_element?(live, "#pair-#{report.detail["candidate"]}")
    refute html =~ "matching did"
    refute has_element?(live, "#unverified")
    assert html =~ "Nothing is outstanding."
  end

  test "Not right? opens on matching's level, and not the same separates the two again", %{
    conn: conn,
    compilation: compilation
  } do
    [compiled] = expressions(compilation)
    report = equated!()
    pair = report.detail["candidate"]

    {:ok, live, _html} = live(conn, ~p"/findings")
    live |> element("#not-right-#{pair}") |> render_click()

    assert has_element?(live, "#level-#{pair}-same_expression[checked]")
    assert has_element?(live, "#decide-#{pair}", "Decide: the same recording")

    live
    |> element("#deciding-#{pair}")
    |> render_change(%{"pair" => pair, "level" => "distinct"})

    refute has_element?(live, "#kept-#{pair}-#{Repo.get!(Candidate, pair).left_id}")

    html =
      live
      |> element("#deciding-#{pair}")
      |> render_submit(%{"pair" => pair, "level" => "distinct"})

    assert expressions(compilation) == [compiled]
    assert {:live, _} = Lifecycle.state(compiled.id)
    assert Repo.get!(Candidate, pair).decision == :distinct
    assert Repo.get!(Ingest.Finding, report.id).cleared_at
    assert html =~ "are not the same"
  end
end
