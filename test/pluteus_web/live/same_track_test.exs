defmodule PluteusWeb.SameTrackTest do
  @moduledoc """
  Saying a track of a song is the same as another, from the song's page (spec-03 §8.3,
  [spec-10] §15.4): the page raises the pair with a track of the recording that plays, and
  the findings surface decides what the two are.
  """

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals
  alias Pluteus.Repo

  setup %{conn: conn} do
    {song, track} = song("Iron Fist")
    {other, other_track} = song("Iron Fist (live)")
    {:ok, member} = Principals.create_principal(%{role: "member"})

    %{
      conn:
        conn
        |> through_proxy(a_subject())
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html"),
      song: song,
      track: track,
      other: other,
      other_track: other_track,
      member: member.id
    }
  end

  describe "spec-03 §8.3. A song's page raises the pair" do
    test "the finder offers another song's track and not this one's own",
         %{conn: conn, song: song, track: track, other_track: other_track} do
      live = opened(conn, song)

      live |> element("#song-same") |> render_click()

      assert has_element?(live, "#song-same[aria-expanded=true]")
      assert has_element?(live, "label[for=same-track-find]", "Which is the same as Iron Fist?")

      live |> form("#same-track-form", %{"typed" => "Iron"}) |> render_change()

      assert has_element?(live, "#same-track-offer-#{other_track}", "Iron Fist (live)")
      assert has_element?(live, "#same-track-offer-#{other_track}-said", "A file on its own")
      refute has_element?(live, "#same-track-offer-#{track}")
      assert has_element?(live, "#same-track-found", "One track found for that.")
      assert has_element?(live, "#shell-announcement", "One track found for that.")
    end

    test "choosing one raises the pair between the two tracks and opens it on Findings",
         %{conn: conn, song: song, track: track, other_track: other_track} do
      live = opened(conn, song)
      live |> element("#song-same") |> render_click()
      live |> form("#same-track-form", %{"typed" => "Iron"}) |> render_change()

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element("#same-track-offer-#{other_track}") |> render_click()

      [left, right] = Enum.sort([track, other_track])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

      assert pair.signal == :member
      assert to == "/findings?pair=#{pair.id}"
    end

    test "a pair already decided not to be the same is offered disabled, saying so",
         %{conn: conn, song: song, track: track, other_track: other_track, member: member} do
      Pluteus.Actor.as(member, fn ->
        {:ok, pair} = Dedup.propose(track, other_track, member)
        {:ok, _} = Dedup.decide(pair.id, :distinct, member)
      end)

      live = opened(conn, song)
      live |> element("#song-same") |> render_click()
      live |> form("#same-track-form", %{"typed" => "Iron"}) |> render_change()

      assert has_element?(live, "#same-track-offer-#{other_track}[disabled]")

      assert has_element?(
               live,
               "#same-track-offer-#{other_track}-said",
               "These two were decided not to be the same"
             )
    end

    test "a recording held twice asks which of its tracks it is before anything is raised",
         %{conn: conn, song: song, other_track: other_track, member: member} do
      [expression] = Catalog.expressions_of(song)

      {:ok, %{manifestation: again}} =
        Pluteus.Actor.as(member, fn ->
          Catalog.add_manifestation(expression.id, "Iron Fist, again")
        end)

      live = opened(conn, song)
      live |> element("#song-same") |> render_click()

      assert has_element?(live, "#same-track-own", "Which of them is it?")

      live |> form("#same-track-form", %{"typed" => "Iron"}) |> render_change()

      assert has_element?(live, "#same-track-offer-#{other_track}[disabled]")
      assert has_element?(live, "#same-track-unready", "Choose which of this recording's tracks")

      live |> form("#same-track-own-form", %{"this" => again.id}) |> render_change()

      refute has_element?(live, "#same-track-offer-#{other_track}[disabled]")
      assert has_element?(live, "#same-track-own-#{again.id}[checked]")

      assert {:error, {:live_redirect, _to}} =
               live |> element("#same-track-offer-#{other_track}") |> render_click()

      [left, right] = Enum.sort([again.id, other_track])
      assert Repo.get_by!(Candidate, left_id: left, right_id: right)
    end

    test "Cancel closes the finder", %{conn: conn, song: song} do
      live = opened(conn, song)
      live |> element("#song-same") |> render_click()
      live |> element("#same-track-cancel") |> render_click()

      refute has_element?(live, "#same-track")
      assert has_element?(live, "#song-same[aria-expanded=false]")
    end
  end

  # A song held as one file on its own, answered as the work and the track it is held as.
  defp song(name) do
    {:ok, %{work: work, manifestation: held}} = Catalog.create_work(name)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, _} = Catalog.create_digital_item(held.id, name)

    {work.id, held.id}
  end

  # The sandbox's member attributed the setup's writes on the connection the page shares;
  # a deployed page has no such actor, so it is cleared before the page is opened.
  defp opened(conn, work) do
    :ok = Pluteus.Actor.set("")
    {:ok, live, _html} = live(conn, ~p"/works/#{work}")
    live
  end
end
