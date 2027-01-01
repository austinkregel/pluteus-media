defmodule PluteusWeb.SongPageTest do
  @moduledoc "A song's page, shown through the recording that plays for the person looking."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ExpressionChoice
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Music.SongPage
  alias Pluteus.Principals
  alias Pluteus.Repo

  setup %{conn: conn} do
    {:ok, %{work: work, expression: first, manifestation: held}} =
      Catalog.create_work("Iron Fist")

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, _} = Catalog.create_digital_item(held.id, "Iron Fist")

    {:ok, %{expression: second}} = Catalog.add_expression(work.id, "Iron Fist (take two)")

    {:ok, %{manifestation: also_held}} =
      Catalog.add_manifestation(second.id, "Iron Fist (take two)")

    {:ok, _} = Catalog.create_digital_item(also_held.id, "Iron Fist (take two)")

    %{
      conn:
        conn
        |> signed_in_as(a_subject())
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html"),
      work: work.id,
      first: first.id,
      second: second.id
    }
  end

  defp opened(conn, work) do
    :ok = Pluteus.Actor.set("")
    {:ok, live, _html} = live(conn, ~p"/works/#{work}")
    live
  end

  describe "§8.4. A song is a page of its own" do
    test "saying what it is, how many recordings it has, and the door to the others",
         %{conn: conn, work: work} do
      live = opened(conn, work)

      assert has_element?(live, "#song-kind", "Song · 2 recordings")
      assert has_element?(live, "#song-name", "Iron Fist")
      assert has_element?(live, "#song-play", "Play")
      assert has_element?(live, "#song-queue", "Queue")
      assert has_element?(live, "#song-versions-door[aria-expanded=false]", "1 other version")
      refute has_element?(live, "#entity")
    end

    test "is a song's alone: a release and a film are presented elsewhere" do
      {:ok, %{work: release}} = Catalog.create_work("Live Hits")
      {:ok, _} = Catalog.categorize(release.id, Place.category_scheme(), "album", :automatic)
      {:ok, %{work: film}} = Catalog.create_work("The Dig")
      {:ok, _} = Catalog.categorize(film.id, Place.category_scheme(), "film", :automatic)

      refute SongPage.drawn?(release.id)
      refute SongPage.drawn?(film.id)
    end
  end

  describe "§8.1. Two recordings nothing tells apart are asked about once" do
    test "the tie says which plays, and Always this one records this person's answer",
         %{conn: conn, work: work} do
      live = opened(conn, work)

      assert has_element?(
               live,
               "#song-tie",
               "2 recordings · no recorded difference · the file on its own plays"
             )

      assert has_element?(live, "#song-tie-yes", "Always this one")

      live |> element("#song-tie-yes") |> render_click()

      refute has_element?(live, "#song-tie")
      assert Repo.aggregate(ExpressionChoice, :count) == 1
    end

    test "Another one opens the recordings to choose from", %{conn: conn, work: work} do
      live = opened(conn, work)
      live |> element("#song-tie-another") |> render_click()

      assert has_element?(live, "#song-versions")
      refute has_element?(live, "#song-tie")
    end

    test "I don't know leaves it asked of nobody until the page is opened again",
         %{conn: conn, work: work} do
      live = opened(conn, work)
      live |> element("#song-tie-unknown") |> render_click()

      refute has_element?(live, "#song-tie")
      assert Repo.aggregate(ExpressionChoice, :count) == 0
    end
  end

  describe "§8.1. Which recording plays is the person's to choose" do
    test "the door lists each, says why the one that plays does, and choosing another records it",
         %{conn: conn, work: work, first: first, second: second} do
      live = opened(conn, work)
      live |> element("#song-versions-door") |> render_click()

      assert has_element?(live, "#song-versions-door[aria-expanded=true]")
      assert has_element?(live, "#song-version-#{first}[checked]")

      assert has_element?(
               live,
               "#song-version-#{first}-said",
               "Kind not said · plays · first of 2 alike"
             )

      live |> element("#song-choosing") |> render_change(%{"expression" => second})

      assert has_element?(live, "#song-version-#{second}[checked]")
      assert has_element?(live, "#song-version-#{second}-said", "plays · your choice")
      assert [%ExpressionChoice{expression_id: ^second}] = Repo.all(ExpressionChoice)
    end

    test "a recording the page never offered raises", %{conn: conn, work: work} do
      live = opened(conn, work)
      live |> element("#song-versions-door") |> render_click()
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(
                 render_change(live, "song-choose", %{"expression" => Ecto.UUID.generate()})
               )

      assert message =~ "not a recording this page offered"
    end
  end

  describe "spec-01 §6.5, [spec-10] §15.3. What kind a recording is, and who said so" do
    test "nobody has said is not yet examined; saying it records it and who said it",
         %{conn: conn, work: work, first: first} do
      live = opened(conn, work)

      assert has_element?(live, "#song-kind-value", "Not said")

      live |> element("#song-say-kind") |> render_click()
      assert has_element?(live, "label[for=song-kind-demo]", "Demo")
      assert has_element?(live, "#song-kind-unsaid[checked]")

      live |> element("#song-kinds-form") |> render_change(%{"kind" => "demo"})

      assert has_element?(live, "#song-kind-value", "Demo")

      assert has_element?(live, "#song-kind-row", "Said by No person on")

      assert Repo.get!(Expression, first).significant_attributes == %{"performance" => "demo"}
      refute is_nil(Repo.get!(Expression, first).attributes_said["performance"]["by"])

      live |> element("#song-say-kind") |> render_click()
      live |> element("#song-kinds-form") |> render_change(%{"kind" => "unsaid"})

      assert Repo.get!(Expression, first).significant_attributes == %{}
      assert has_element?(live, "#song-kind-value", "Not said")
    end

    test "a kind the vocabulary does not hold raises", %{conn: conn, work: work} do
      live = opened(conn, work)
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(render_change(live, "song-kind", %{"kind" => "bootleg"}))

      assert message =~ "not a kind this page offers"
    end
  end

  describe "§15.4. A decision that two recordings are one song is changed from the song" do
    setup %{work: work} do
      {:ok, member} = Principals.create_principal(%{role: "member"})
      {:ok, %{work: other, manifestation: demo}} = Catalog.create_work("Iron Fist (demo)")

      {:ok, _} =
        Catalog.categorize(other.id, Place.category_scheme(), "music_recording", :automatic)

      {:ok, %{digital_item: demo_held}} = Catalog.create_digital_item(demo.id, "Iron Fist (demo)")

      [kept | _] =
        Catalog.expressions_of(work) |> Enum.flat_map(&Catalog.manifestations_of(&1.id))

      [kept_held | _] = Catalog.digital_items_of(kept.id)

      {:ok, pair} = Dedup.propose(kept_held.id, demo_held.id, member.id)
      {:ok, _} = Dedup.decide(pair.id, :same_work, member.id, kept: kept_held.id)

      %{pair: pair, kept: kept_held.id, demo: demo.id, member: member.id}
    end

    test "the recording joined is listed with who joined it, and Not right? separates them",
         %{conn: conn, work: work, pair: pair} do
      live = opened(conn, work)

      assert has_element?(live, "#song-also-#{pair.id}", "Iron Fist (demo)")

      assert has_element?(live, "#song-also-#{pair.id}", "Said by")
      assert has_element?(live, "#decide-how-#{pair.id}", "Change")

      live |> element("#decide-how-#{pair.id}") |> render_click()
      assert has_element?(live, "#level-#{pair.id}-same_work[checked]")

      live
      |> element("#deciding-#{pair.id}")
      |> render_change(%{"pair" => pair.id, "level" => "distinct"})

      live
      |> element("#deciding-#{pair.id}")
      |> render_submit(%{"pair" => pair.id, "level" => "distinct"})

      assert Repo.get!(Candidate, pair.id).decision == :distinct
      refute has_element?(live, "#song-also-#{pair.id}")
      assert has_element?(live, "#song-decided", "· not the same")
      assert has_element?(live, "#song-kind", "Song · 2 recordings")
    end

    test "spec-03 §8.3 one that left a position another track has since taken says what holds it",
         %{conn: conn, work: work, pair: pair, kept: kept, demo: demo, member: member} do
      {:ok, %{manifestation: disc}} = Catalog.create_work("Early Takes")
      {:ok, _} = Catalog.add_manifestation_part(disc.id, demo, 4)
      live = opened(conn, work)

      {:ok, _} =
        Pluteus.Actor.as(member, fn ->
          {:ok, _} = Dedup.redecide(pair.id, :same_manifestation, member, kept: kept)
          {:ok, %{manifestation: wren}} = Catalog.create_work("The Wren")
          Catalog.add_manifestation_part(disc.id, wren.id, 4)
        end)

      decided = Repo.get!(Candidate, pair.id)
      live |> element("#decide-how-#{pair.id}") |> render_click()
      chosen = %{"pair" => pair.id, "level" => "distinct"}
      live |> element("#deciding-#{pair.id}") |> render_change(chosen)
      live |> element("#deciding-#{pair.id}") |> render_submit(chosen)

      assert has_element?(live, "#flash-error", ~r/Position held by .*The Wren/)
      assert has_element?(live, "#deciding-#{pair.id}")
      assert Repo.get!(Candidate, pair.id) == decided
    end

    test "each half is named as its own song, though both are under one now",
         %{conn: conn, work: work, pair: pair} do
      live = opened(conn, work)
      live |> element("#decide-how-#{pair.id}") |> render_click()

      assert has_element?(live, "#deciding-#{pair.id} label", "Iron Fist (demo)")
    end

    test "keeping the other name of a song with nothing else puts it in the bin, and the page goes to the one kept",
         %{conn: conn} do
      {:ok, member} = Principals.create_principal(%{role: "member"})
      lone = lone_song!("Blood Red Summer")
      acoustic = lone_song!("Blood Red Summer (acoustic)")

      {:ok, pair} = Dedup.propose(lone.held, acoustic.held, member.id)
      {:ok, _} = Dedup.decide(pair.id, :same_work, member.id, kept: lone.held)

      live = opened(conn, lone.work)
      live |> element("#decide-how-#{pair.id}") |> render_click()

      chosen = %{"pair" => pair.id, "level" => "same_work", "kept" => acoustic.held}
      live |> element("#deciding-#{pair.id}") |> render_change(chosen)

      {:error, {:live_redirect, %{to: to}}} =
        live |> element("#deciding-#{pair.id}") |> render_submit(chosen)

      assert to == "/works/#{acoustic.work}"
      assert {:recycled, _, _} = Pluteus.Lifecycle.state(lone.work)
      assert {:live, _} = Pluteus.Lifecycle.state(acoustic.work)
    end
  end

  defp lone_song!(title) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(title)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, %{digital_item: held}} = Catalog.create_digital_item(manifestation.id, title)

    %{work: work.id, held: held.id}
  end
end
