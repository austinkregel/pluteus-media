defmodule PluteusWeb.FindingPairEquationTest do
  @moduledoc "A pair that matching made one, as it is shown, seen and undone."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.IngestFixtures
  import Pluteus.MusicBrainzFixtures

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Corpus
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.HeldTwiceFixtures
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

    [_album, compilation] =
      ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    before = expressions(compilation)
    %{conn: conn, compilation: compilation, before: before, report: equated!()}
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 it says what matching joined, and against what",
       %{conn: conn, report: %{detail: %{"candidate" => pair}}} do
    live = opened!(conn, pair)
    %{left_id: left, right_id: right} = Repo.get!(Candidate, pair)

    assert has_element?(live, "#pair-standing", "Joined by matching")
    assert has_element?(live, "#pair-facts", "Matching against MusicBrainz")
    assert has_element?(live, "#pair-facts", "one recording now")
    halves = render(element(live, "#half-#{left}")) <> render(element(live, "#half-#{right}"))
    assert halves =~ "#{isolated("Album")}, track 1"
    assert halves =~ "#{isolated("Compilation")}, track 1"
    assert has_element?(live, "#compared-musicbrainz_recording", @song)
  end

  test "a report someone else cleared meanwhile is said to be already decided",
       %{conn: conn, report: report} do
    live = opened!(conn, report.detail["candidate"])
    {:ok, member} = Principals.create_principal(%{role: "member"})
    {:ok, cleared} = Ingest.clear_finding(report.id, member.id)

    live |> element("#pair-seen") |> render_click()

    assert has_element?(live, "#flash-error", "Already decided")
    refute has_element?(live, "#last-decided")
    refute has_element?(live, "#pair-seen")
    assert Repo.reload!(report).cleared_by == cleared.cleared_by
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 Mark seen clears the report and leaves the equation standing",
       %{conn: conn, report: report, compilation: compilation, before: before} do
    live = opened!(conn, report.detail["candidate"])
    live |> element("#pair-seen", "Mark seen") |> render_click()

    assert Repo.reload!(report).cleared_at
    refute expressions(compilation) == before
    refute has_element?(live, "#pair-seen")
    assert has_element?(live, "#last-decided", "1 seen")
    assert has_element?(live, "#pair-standing", "Joined by matching")
    refute has_element?(live, "#rail-findings-count", "1 to decide")
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 it opens on matching's level, and not the same separates the two again",
       %{conn: conn, report: report, compilation: compilation, before: [compiled]} do
    pair = report.detail["candidate"]
    live = opened!(conn, pair)

    assert has_element?(live, "#level-#{pair}-same_expression[checked]")
    assert has_element?(live, "#decide-#{pair}", "Decide: the same recording")
    undone!(live, pair)

    assert expressions(compilation) == [compiled]
    assert {:live, _} = Lifecycle.state(compiled.id)
    assert Repo.get!(Candidate, pair).decision == :distinct
    assert Repo.reload!(report).cleared_at
    assert has_element?(live, "#last-decided", "· not the same")
    assert has_element?(live, "#pair-standing", "Decided")
    refute has_element?(live, "#pair-seen")
  end

  test "spec-03 §8.3 one whose half left a position another track has since taken says what holds it",
       %{conn: conn, report: %{detail: %{"candidate" => pair}}} do
    live = opened!(conn, pair)
    left = Repo.get!(Candidate, pair).left_id

    live
    |> element("#deciding-#{pair}")
    |> render_submit(%{"pair" => pair, "level" => "same_manifestation", "kept" => left})

    %{decision: :same_manifestation, moved: %{"manifestation" => recycled}} =
      decided = Repo.get!(Candidate, pair)

    [%{whole_id: disc, position: position}] = Catalog.wholes_of(recycled)
    {:ok, member} = Principals.create_principal(%{role: "member"})

    {:ok, _} =
      Actor.as(member.id, fn ->
        {:ok, %{manifestation: wren}} = Catalog.create_work("The Wren")
        Catalog.add_manifestation_part(disc, wren.id, position)
      end)

    live = opened!(conn, pair)

    assert has_element?(
             live,
             "#level-#{pair}-same_expression-said",
             "Position held by #{isolated("The Wren")}"
           )

    assert has_element?(live, "#level-#{pair}-same_expression[disabled]")
    assert has_element?(live, "#decide-#{pair}[disabled]")
    undone!(live, pair)

    assert has_element?(
             live,
             "#flash-error",
             "Not decided · position held by #{isolated("The Wren")}"
           )

    assert has_element?(live, "#deciding-#{pair}")
    assert Repo.get!(Candidate, pair) == decided
  end

  test "spec-03 §8.3 one that other decisions made one says the pair it follows",
       %{conn: conn, report: report} do
    {:ok, member} = Principals.create_principal(%{role: "member"})

    {two, following} =
      Actor.as(member.id, fn ->
        [one, two, three] =
          for name <- ["Lantern Bay", "The Wren", "Harbour"],
              do: HeldTwiceFixtures.held!(name, "film", "films/#{name}.mkv", bytes: "one film")

        3 = Dedup.detect()
        same!(one, two, member)
        same!(one, three, member)
        {two, same!(two, three, member)}
      end)

    assert %{"follows" => [first, _second]} = following.moved
    %{left_id: left, right_id: right} = Repo.get!(Candidate, first)
    joined = if two.holding in [left, right], do: "The Wren", else: "Harbour"

    report
    |> Ecto.Changeset.change(detail: %{"candidate" => following.id})
    |> Repo.update!()

    live = opened!(conn, following.id)
    undone!(live, following.id)

    assert has_element?(
             live,
             "#flash-error",
             "Not decided · follows #{isolated("Lantern Bay")} and #{isolated(joined)} · 1 more"
           )

    assert has_element?(live, "#deciding-#{following.id}")
    assert Repo.get!(Candidate, following.id).moved == following.moved
    refute Repo.reload!(report).cleared_at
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
    :ok = Actor.set("")
    report
  end

  defp opened!(conn, pair) do
    {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair}")
    live
  end

  defp undone!(live, pair) do
    chosen = %{"pair" => pair, "level" => "distinct"}
    live |> element("#deciding-#{pair}") |> render_change(chosen)
    refute has_element?(live, "#kept-#{pair}-#{Repo.get!(Candidate, pair).left_id}")
    live |> element("#deciding-#{pair}") |> render_submit(chosen)
  end

  defp same!(kept, other, member) do
    [left, right] = Enum.sort([kept.holding, other.holding])
    pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

    {:ok, decided} =
      Dedup.decide(pair.id, :same_manifestation, member.id, kept: kept.holding, follow: true)

    decided
  end
end
