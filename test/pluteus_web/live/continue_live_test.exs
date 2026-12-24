defmodule PluteusWeb.ContinueLiveTest do
  @moduledoc "The Continue page."

  use PluteusWeb.ConnCase, async: true

  import Pluteus.ConsumptionFixtures
  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Pluteus.Catalog
  alias Pluteus.Events
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias PluteusWeb.Device

  setup %{conn: conn} do
    _system = Principals.system!()
    subject = a_subject()
    conn = conn |> through_proxy(subject) |> on_a_surface()
    browser = get(conn, ~p"/everything").resp_cookies[Device.cookie()].value

    %{
      conn: Plug.Test.put_req_cookie(conn, Device.cookie(), browser),
      browser: browser,
      principal: principal(subject),
      inbox: inbox!()
    }
  end

  test "spec-10 §13.4 with nothing left part way through, says so", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/continue")

    assert has_element?(live, "#rows-none", "Nothing part way through")
    refute has_element?(live, "#further-heading")
  end

  describe "spec-10 §13.4 A series with an episode left part way through" do
    setup %{inbox: inbox, principal: principal} do
      %{series: series, episodes: [_first, second] = episodes} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      television = PrincipalFixtures.a_device(principal.id, "Living room television")
      position!(principal.id, second.res, television.id, 600_000, playing: false)

      %{series: series, episodes: episodes}
    end

    test "says which episode, how far in and on what device",
         %{conn: conn, series: series} do
      {:ok, live, _html} = live(conn, ~p"/continue")

      assert has_element?(live, "#row-#{series}", "Pinwheel")

      assert has_element?(
               live,
               "#left-off-#{series}-member",
               "Season 1, episode 2 · #{isolated("102 - Square Peg")}"
             )

      assert has_element?(
               live,
               "#left-off-#{series}-reached",
               "10:00 of 30:00, on #{isolated("Living room television")}"
             )
    end

    test "opens at the episode, and its play button starts the episode",
         %{conn: conn, series: series, episodes: [_first, second]} do
      {:ok, live, _html} = live(conn, ~p"/continue")

      assert has_element?(live, ~s|#row-#{series}[href="/works/#{second.work}/play"]|)

      assert has_element?(live, "#play-#{series}", "Resume")

      live |> element("#play-#{series}") |> render_click()

      assert_redirect(live, ~p"/works/#{second.work}/play?playing=true")
    end

    test "says the same where a search within Continue reaches it",
         %{conn: conn, series: series, episodes: [_first, second]} do
      {:ok, live, _html} = live(conn, ~p"/search?#{[q: "Pinwheel", in: "continue"]}")

      assert has_element?(live, ~s|#row-#{series}[href="/works/#{second.work}/play"]|)
      assert has_element?(live, "#left-off-#{series}-reached", "10:00 of 30:00")
      assert has_element?(live, "#dismiss-#{series}")
    end
  end

  test "spec-10 §13.4 a film left off here is said to have been left on this browser",
       %{conn: conn, principal: principal, browser: browser} do
    %{work: film} = resumable_work!(principal.id)
    position!(principal.id, film.id, browser, position(), playing: false)

    {:ok, live, _html} = live(conn, ~p"/continue")

    assert has_element?(live, "#left-off-#{film.id}-reached", "15:00 of 2:00:00, on this browser")
    refute has_element?(live, "#left-off-#{film.id}-member")
  end

  test "spec-10 §13.4 an episode finished brings the next, and says what was passed over",
       %{conn: conn, principal: principal, inbox: inbox} do
    %{series: series, episodes: [first, third]} =
      series!(inbox, ["101 - Pilot.mkv", "103 - Square Peg.mkv"])

    {:ok, %{manifestation: between}} =
      Catalog.create_work(%{nomen_string: "Not held", provenance: :automatic})

    [%{id: expression} | _rest] = Catalog.expressions_of(series)
    [%{id: gathering} | _more] = Catalog.manifestations_of(expression)
    {:ok, _part} = Catalog.add_manifestation_part(gathering, between.id, 1002)

    {:ok, _event} = Events.record(principal.id, first.res, "completed")

    {:ok, live, _html} = live(conn, ~p"/continue")

    assert has_element?(live, ~s|#row-#{series}[href="/works/#{third.work}/play"]|)
    assert has_element?(live, "#left-off-#{series}-member", "Season 1, episode 3")

    assert has_element?(
             live,
             "#left-off-#{series}-reached",
             "Next · not started · 1 before it not playable"
           )

    assert has_element?(live, "#play-#{series}", "Play")
    refute has_element?(live, "#play-#{series}", "Resume")
  end

  describe "spec-10 §13.4 Dismissing" do
    setup %{principal: principal, browser: browser} do
      films =
        for {name, at} <- [
              {"The Long Goodbye", ~U[2026-09-09 20:00:00.000000Z]},
              {"Harbour", ~U[2026-09-08 20:00:00.000000Z]}
            ] do
          %{work: film} = resumable_work!(principal.id, name)

          position!(principal.id, film.id, browser, position(), reported_at: at, playing: false)

          film.id
        end

      %{films: films}
    end

    test "takes the row away for good, says nothing, and moves to the next row",
         %{conn: conn, films: [first, second]} do
      {:ok, live, _html} = live(conn, ~p"/continue")

      live |> element("#dismiss-#{first}") |> render_click()

      focused = "row-#{second}"
      assert_push_event(live, "focus-entry", %{id: ^focused})
      refute has_element?(live, "#row-#{first}")
      refute has_element?(live, "#selection-notice")

      {:ok, again, _html} = live(conn, ~p"/continue")

      refute has_element?(again, "#row-#{first}")
      assert has_element?(again, "#row-#{second}")
    end

    test "the last row moves to the one before it, and the only one to the heading",
         %{conn: conn, films: [first, second]} do
      {:ok, live, _html} = live(conn, ~p"/continue")

      live |> element("#dismiss-#{second}") |> render_click()

      focused = "row-#{first}"
      assert_push_event(live, "focus-entry", %{id: ^focused})

      live |> element("#dismiss-#{first}") |> render_click()

      assert_push_event(live, "focus-entry", %{id: "surface-heading"})
      assert has_element?(live, "#surface-heading", "Continue")
      assert has_element?(live, "#rows-none")
    end

    test "is offered nowhere but in Continue", %{conn: conn, films: [first, _second]} do
      {:ok, live, _html} = live(conn, ~p"/everything?category=film")

      assert has_element?(live, "#row-#{first}")
      refute has_element?(live, "#dismiss-#{first}")
    end
  end

  defp principal(subject) do
    Principals.principal_for(
      Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)[:issuer],
      subject
    )
  end
end
