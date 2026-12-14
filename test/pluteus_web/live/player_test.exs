defmodule PluteusWeb.PlayerTest do
  @moduledoc """
  Watching something on the player (spec-10 §12.4, §13): where a person is in it, where
  they are taken back to, what finishing it does, and what follows it.

  The element that plays is the browser's, so what it reports is sent here the way its hook
  sends it. What the hook does with what the page gives it is the browser tests' to assert.
  """

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Events
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Preferences
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Repo
  alias PluteusWeb.Device

  # Long enough for §13.2 to keep a position in, which a fixture's own second is not.
  @half_an_hour 1_800_000

  # One browser throughout, as the cookie it was enrolled with makes it: each request without
  # one is a browser nobody has met.
  setup %{conn: conn} do
    _system = Principals.system!()
    subject = a_subject()

    conn = conn |> through_proxy(subject) |> on_a_surface()
    device = get(conn, ~p"/everything").resp_cookies[Device.cookie()].value

    %{
      conn: Plug.Test.put_req_cookie(conn, Device.cookie(), device),
      subject: subject,
      device: device,
      inbox: inbox!()
    }
  end

  describe "§13.1, §13.3. The player opens where the person stopped" do
    test "nothing reported opens at the beginning and says nothing of stopping",
         %{conn: conn, inbox: inbox} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      assert has_element?(live, ~s|#player-transport-#{first.res}[data-at="0"]|)
      refute has_element?(live, "#player-resume")
      refute has_element?(live, "#player-unkept")
    end

    test "a position the player reported is where it opens, said with how much is left",
         %{conn: conn, inbox: inbox} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      reached(live, 600_000)

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      assert has_element?(live, ~s|#player-transport-#{first.res}[data-at="600000"]|)

      said = live |> element("#player-resume-said") |> render()

      assert said =~ "You stopped at"
      assert said =~ "10:00"
      assert said =~ "on this browser"
      assert has_element?(live, "#player-from-start", "From the beginning")
      refute has_element?(live, "#player-further")
    end

    # §13.3: a resume that goes back further than the threshold is stated rather than done
    # silently, and the place it would otherwise have lost is one press away.
    test "another device's earlier position is said to be one, with how far this one had got",
         %{conn: conn, inbox: inbox, subject: subject} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      reached(live, 1_200_000, false)

      principal = principal(subject)
      television = PrincipalFixtures.a_device(principal.id, "Living room television")

      {:ok, _kept} =
        Events.report_position(%{
          principal_id: principal.id,
          device_id: television.id,
          res_id: first.res,
          position: 600_000,
          unit: :millisecond,
          reported_at: DateTime.add(DateTime.utc_now(), 60, :second),
          sequence: 1,
          playing: false
        })

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      assert has_element?(live, ~s|#player-transport-#{first.res}[data-at="600000"]|)

      said = live |> element("#player-resume-said") |> render()

      assert said =~ "on Living room television"
      assert said =~ "This browser had reached"
      assert said =~ "20:00"
      assert has_element?(live, "#player-further", "Go there")
    end

    test "a browser that is no device of theirs says that nothing is kept",
         %{conn: conn, inbox: inbox, subject: subject, device: device} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      principal = principal(subject)

      {1, _none} =
        Repo.update_all(
          from(c in DeviceCredential, where: c.device_id == ^device),
          set: [revoked_at: DateTime.utc_now(), revoked_by: principal.id]
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      assert has_element?(live, "#player-unkept")

      reached(live, 600_000)

      assert Events.positions_for(principal.id, first.res) == []
    end
  end

  describe "§13.2. Playing to the end finishes it" do
    test "it is recorded as finished once, and nothing offers to go back to it",
         %{conn: conn, inbox: inbox, subject: subject} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      reached(live, 600_000)

      # The credits, which are past the ceiling and still playing, and then the end.
      reached(live, @half_an_hour - 30_000)
      reached(live, @half_an_hour - 20_000)
      finished(live)

      principal = principal(subject)

      assert Events.play_count(principal.id, first.res, "completed") == 1
      assert Events.resumable(principal.id) == []

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      refute has_element?(live, "#player-resume")
      assert has_element?(live, ~s|#player-transport-#{first.res}[data-at="0"]|)
    end

    test "watched again, it is finished again",
         %{conn: conn, inbox: inbox, subject: subject} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      for _sitting <- 1..2 do
        reached(live, 600_000)
        finished(live)
      end

      assert Events.play_count(principal(subject).id, first.res, "completed") == 2
    end
  end

  describe "§12.4. At the end of an episode the next is offered" do
    setup %{inbox: inbox} do
      a_series(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])
    end

    test "by name, with how long the offer stands", %{conn: conn, episodes: [first, _second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      refute has_element?(live, "#player-offer")

      finished(live)

      offer = live |> element("#player-offer") |> render()

      assert offer =~ "102 - Square Peg"
      assert offer =~ "in 10 seconds"
      refute has_element?(live, "#player-offer-missing")
    end

    test "taking it opens the next one here and starts it",
         %{conn: conn, episodes: [first, second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live)

      live |> element("#player-offer-take") |> render_click()

      assert_patched(live, ~p"/works/#{second.work}/play")
      assert has_element?(live, ~s|#player-transport-#{second.res}[data-starting="true"]|)
      refute has_element?(live, "#player-transport-#{first.res}")
      refute has_element?(live, "#player-offer")
      assert has_element?(live, "h1", "102 - Square Peg")
    end

    test "left alone, it opens the next one and leaves it paused",
         %{conn: conn, episodes: [first, second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live)

      for left <- 9..1//-1 do
        tick(live)
        assert has_element?(live, "#player-offer", "in #{left} second")
      end

      tick(live)

      assert_patch(live, ~p"/works/#{second.work}/play")
      assert has_element?(live, ~s|#player-transport-#{second.res}[data-starting="false"]|)
    end

    test "declining it stays where it is, and a tick already sent moves nothing",
         %{conn: conn, episodes: [first, _second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live)
      offer = standing(live)

      live |> element("#player-offer-cancel") |> render_click()
      send(live.pid, {:offer_tick, offer})

      refute has_element?(live, "#player-offer")
      assert has_element?(live, "#player-transport-#{first.res}")
    end

    # §17.8 has reduced motion disable auto-advance whatever else is set.
    test "under reduced motion it waits to be taken",
         %{conn: conn, subject: subject, episodes: [first, second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live, true)

      offer = live |> element("#player-offer") |> render()

      assert offer =~ "102 - Square Peg"
      refute offer =~ "second"

      # The preference says so on a browser whose system does not.
      {:ok, _set} = Preferences.set(principal(subject).id, "motion", "reduced")

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live)

      refute live |> element("#player-offer") |> render() =~ "second"

      live |> element("#player-offer-take") |> render_click()

      assert_patched(live, ~p"/works/#{second.work}/play")
    end

    test "a person who turned the offer off is made none",
         %{conn: conn, subject: subject, episodes: [first, _second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      {:ok, _set} = Preferences.set(principal(subject).id, "next_member_offer", "off")

      finished(live)

      refute has_element?(live, "#player-offer")
    end

    test "the last of them has nothing after it", %{conn: conn, episodes: [_first, second]} do
      {:ok, live, _html} = live(conn, ~p"/works/#{second.work}/play")
      finished(live)

      refute has_element?(live, "#player-offer")
    end
  end

  describe "§12.4. A run of episodes with a gap in it" do
    # The one after the gap is what can be watched next, and it is said not to be the next.
    test "offers the one after it, and says one was passed over",
         %{conn: conn, inbox: inbox} do
      %{episodes: [first, _third]} = a_series(inbox, ["101 - Pilot.mkv", "103 - Square Peg.mkv"])

      {:ok, %{manifestation: between}} =
        Catalog.create_work(%{nomen_string: "Not held", provenance: :automatic})

      [%{inspiration_id: series}] = Catalog.inspirations_of(first.work)
      [%{id: expression} | _rest] = Catalog.expressions_of(series)
      [%{id: gathering} | _more] = Catalog.manifestations_of(expression)

      {:ok, _part} = Catalog.add_manifestation_part(gathering, between.id, 1002)

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")
      finished(live)

      assert has_element?(live, "#player-offer", "103 - Square Peg")
      assert has_element?(live, "#player-offer-missing", "The one before it cannot be played.")
    end

    # Filed under a series and numbered by nothing, so which comes after which is not
    # recorded and the order they are listed in is no answer.
    test "offers nothing after an episode nobody numbered", %{conn: conn, inbox: inbox} do
      prefix = unique_prefix()

      for name <- ["Pilot.mkv", "Square Peg.mkv"],
          do: drop!(inbox, "#{prefix}/TV/Pinwheel/#{name}", media!(:film))

      for episode <- placed(inbox) do
        {:ok, _extent} = Addressing.record_extent(episode.res, :millisecond, @half_an_hour)

        {:ok, live, _html} = live(conn, ~p"/works/#{episode.work}/play")
        finished(live)

        refute has_element?(live, "#player-offer")
      end
    end
  end

  describe "Starting, as a person asked for it" do
    # The address a person is left at does not ask again, so going back to it or opening it
    # later is not pressing play.
    test "play pressed elsewhere opens the player starting, at its own plain address",
         %{conn: conn, inbox: inbox} do
      drop!(inbox, "#{unique_prefix()}/movies/Duck and Cover (1951).mkv", media!(:film))
      [film] = placed(inbox)

      {:ok, browse, _html} = live(conn, ~p"/everything?category=film")

      {:ok, live, _html} =
        browse
        |> element("#play-#{film.work}")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(live, ~s|#player-transport-#{film.res}[data-starting="true"]|)

      {:ok, again, _html} = live(conn, ~p"/works/#{film.work}/play")

      assert has_element?(again, ~s|#player-transport-#{film.res}[data-starting="false"]|)
    end

    test "a browser waiting for a press says so, and stops saying it once it plays",
         %{conn: conn, inbox: inbox} do
      %{episodes: [first | _rest]} = a_series(inbox, ["101 - Pilot.mkv"])

      {:ok, live, _html} = live(conn, ~p"/works/#{first.work}/play")

      render_hook(live, "medium-not-started", %{"cause" => "NotAllowedError", "why" => "…"})

      assert has_element?(
               live,
               ~s|#player-waiting[role="status"]|,
               "This browser is waiting for you to press Play."
             )

      reached(live, 1_000)

      refute has_element?(live, "#player-waiting")

      render_hook(live, "medium-not-started", %{
        "cause" => "NotSupportedError",
        "why" => "NotSupportedError: no supported source"
      })

      assert has_element?(live, "#player-waiting", "NotSupportedError: no supported source")
    end
  end

  # What the hook sends as the element plays.
  defp reached(live, position_ms, playing? \\ true) do
    render_hook(live, "medium-position", %{"position_ms" => position_ms, "playing" => playing?})
  end

  # `still?` is whether the browser asks for reduced motion.
  defp finished(live, still? \\ false),
    do: render_hook(live, "medium-finished", %{"position_ms" => 1_000, "still" => still?})

  # The offer standing now, which a tick is counted against.
  defp standing(live), do: :sys.get_state(live.pid).socket.assigns.offer

  defp tick(live), do: send(live.pid, {:offer_tick, standing(live)})

  defp principal(subject) do
    Principals.principal_for(
      Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)[:issuer],
      subject
    )
  end

  # Episodes a match file names and numbers, in their order, each with the length an episode
  # has. A name begins with its season and its number, as a household writes them.
  defp a_series(inbox, file_names) do
    prefix = unique_prefix()

    for name <- file_names,
        do: drop!(inbox, "#{prefix}/Season 01/#{name}", media!(:film))

    numbered =
      for <<season::binary-size(1), episode::binary-size(2), _rest::binary>> = name <- file_names,
          do: "Episode: S0#{season}E#{episode}: Season 01/#{name}\n"

    drop!(inbox, "#{prefix}/.plexmatch", "Title: Pinwheel\nYear: 1982\n#{numbered}")

    episodes = placed(inbox)

    for %{work: work, res: res} <- episodes do
      "television_episode" = Catalog.category_of(work, Place.category_scheme())
      {:ok, _extent} = Addressing.record_extent(res, :millisecond, @half_an_hour)
    end

    %{episodes: episodes}
  end

  # What was dropped, placed and normalized, by the order of its paths.
  defp placed(inbox) do
    ids = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
    Normalize.normalize_due()

    ids
    |> Enum.map(&Ingest.get_acquisition!/1)
    |> Enum.filter(&(&1.media_class == :video))
    |> Enum.sort_by(& &1.inbox_path)
    |> Enum.map(fn acquisition ->
      res = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

      %{work: Catalog.work_of(res), res: res}
    end)
  end
end
