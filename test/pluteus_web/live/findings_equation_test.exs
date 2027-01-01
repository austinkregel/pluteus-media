defmodule PluteusWeb.FindingsEquationTest do
  @moduledoc "Equations matched and reported on the findings surface, and undone from it."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.IngestFixtures
  import Pluteus.MusicBrainzFixtures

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

    [album, compilation] =
      ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)

    conn =
      conn
      |> signed_in_as(a_subject())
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

    :ok = Pluteus.Actor.set("")

    report
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 the card says what matching joined, and against what",
       %{
         conn: conn,
         album: album,
         compilation: compilation
       } do
    report = equated!()
    pair = report.detail["candidate"]

    assert expressions(compilation) == expressions(album)

    {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair}")

    assert has_element?(live, "#pair-#{pair}", "Joined by matching")
    assert has_element?(live, "#pair-#{pair}", "Matching against MusicBrainz")
    assert has_element?(live, "#pair-#{pair}", "#{isolated("Album")}, track 1")
    assert has_element?(live, "#pair-#{pair}", "#{isolated("Compilation")}, track 1")
    assert has_element?(live, "#pair-#{pair}", "one recording now")
    assert has_element?(live, "#rail-findings-count", "Nothing to decide")
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 Seen clears the report and leaves the equation standing",
       %{
         conn: conn,
         album: album,
         compilation: compilation
       } do
    report = equated!()

    {:ok, live, _html} = live(conn, ~p"/findings/kinds/equated")
    pair = "/findings/pairs/#{report.detail["candidate"]}"

    assert has_element?(live, "#finding-#{report.id}-link[href='#{pair}']")
    live |> element("#kind-seen", "Seen 1") |> render_click()

    assert expressions(compilation) == expressions(album)
    assert Repo.get!(Ingest.Finding, report.id).cleared_at

    refute has_element?(live, "#finding-#{report.id}")
    assert has_element?(live, "#findings-decided", "1 seen")
    assert has_element?(live, "#findings-kind-open", "None open")
  end

  test "spec-05 §8.4 criterion 18 spec-10 §16.1 Not right? opens on matching's level, and not the same separates the two again",
       %{
         conn: conn,
         compilation: compilation
       } do
    [compiled] = expressions(compilation)
    report = equated!()
    pair = report.detail["candidate"]

    {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair}")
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
    assert html =~ "· not the same"
  end

  describe "spec-03 §8.3 an equation that cannot be undone as it stands" do
    test "whose half left a position another track has since taken, says what holds it",
         %{conn: conn} do
      pair = equated!().detail["candidate"]
      {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair}")
      {:ok, elsewhere, _html} = live(conn, ~p"/findings/pairs/#{pair}")

      elsewhere |> element("#not-right-#{pair}") |> render_click()
      left = Repo.get!(Candidate, pair).left_id
      chosen = %{"pair" => pair, "level" => "same_manifestation", "kept" => left}
      elsewhere |> element("#deciding-#{pair}") |> render_submit(chosen)

      %{decision: :same_manifestation, moved: %{"manifestation" => recycled}} =
        decided = Repo.get!(Candidate, pair)

      [%{whole_id: disc, position: position}] = Catalog.wholes_of(recycled)
      {:ok, member} = Principals.create_principal(%{role: "member"})

      {:ok, _} =
        Pluteus.Actor.as(member.id, fn ->
          {:ok, %{manifestation: wren}} = Catalog.create_work("The Wren")
          Catalog.add_manifestation_part(disc, wren.id, position)
        end)

      live |> element("#not-right-#{pair}") |> render_click()

      assert has_element?(
               live,
               "#level-#{pair}-same_expression-said",
               "Position held by #{isolated("The Wren")}"
             )

      assert has_element?(live, "#level-#{pair}-same_expression[disabled]")
      assert has_element?(live, "#decide-#{pair}[disabled]")
      undone!(live, pair)

      assert has_element?(live, "#flash-error", "Position held by #{isolated("The Wren")}")
      assert has_element?(live, "#deciding-#{pair}")
      assert Repo.get!(Candidate, pair) == decided
    end

    test "that other decisions made one, says the pair it follows", %{conn: conn} do
      report = equated!()
      {:ok, member} = Principals.create_principal(%{role: "member"})

      [one, two, three] =
        Pluteus.Actor.as(member.id, fn ->
          for name <- ["Lantern Bay", "The Wren", "Harbour"],
              do: HeldTwiceFixtures.held!(name, "film", "films/#{name}.mkv", bytes: "one film")
        end)

      following =
        Pluteus.Actor.as(member.id, fn ->
          3 = Dedup.detect()
          same!(one, two, member)
          same!(one, three, member)
          same!(two, three, member)
        end)

      assert %{"follows" => [first, _second]} = following.moved
      %{left_id: left, right_id: right} = Repo.get!(Candidate, first)
      joined = if two.holding in [left, right], do: "The Wren", else: "Harbour"

      report
      |> Ecto.Changeset.change(detail: %{"candidate" => following.id})
      |> Repo.update!()

      {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{following.id}")
      live |> element("#not-right-#{following.id}") |> render_click()
      undone!(live, following.id)

      assert has_element?(
               live,
               "#flash-error",
               "Follows #{isolated("Lantern Bay")} and #{isolated(joined)} · 1 more"
             )

      assert has_element?(live, "#deciding-#{following.id}")
      assert Repo.get!(Candidate, following.id).moved == following.moved
    end

    defp undone!(live, pair) do
      chosen = %{"pair" => pair, "level" => "distinct"}
      live |> element("#deciding-#{pair}") |> render_change(chosen)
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
end
