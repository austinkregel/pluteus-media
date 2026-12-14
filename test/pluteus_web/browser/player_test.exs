defmodule PluteusWeb.Browser.PlayerTest do
  @moduledoc """
  The player as a browser plays through it ([spec-10] §12.3, §12.4, §13).

  Where the element opens, what it plays next and what it tells the deployment are its
  hook's, and a rendered page carries none of it. The film is H.264 in Matroska, which is
  what most of a household's are and what Chromium plays as it is held.
  """

  use PluteusWeb.BrowserCase

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Events
  alias Pluteus.Events.ResumePosition
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.IngestFixtures
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Repo

  @sound [{"eng", "aac", nil}]

  describe "§13.3. It opens where the person stopped" do
    test "there, paused, and play carries on from it", %{principal: principal} do
      film = a_film!(duration: 20)
      stopped!(principal, film.res, 8_000)

      browser = open!("/works/#{film.work}/play")
      settled!(browser, 8)

      assert Browser.evaluate(browser, "#{medium()} return m.paused;")

      assert Browser.evaluate(browser, """
             return document.querySelector("#player-elapsed").textContent.trim();
             """) == "0:08"

      Browser.click(browser, "#player-play")
      Browser.await(browser, "#{medium()} return !m.paused && m.currentTime > 8.3;")
    end

    test "the beginning is one press away", %{principal: principal} do
      film = a_film!(duration: 20)
      stopped!(principal, film.res, 8_000)

      browser = open!("/works/#{film.work}/play")
      settled!(browser, 8)

      Browser.click(browser, "#player-from-start")
      settled!(browser, 0)
    end

    # A holding in several files is one sequence, so a position past the first file is in
    # the second, and the first ending is not the holding ending.
    test "in the file that holds it, and one file leads on to the next",
         %{principal: principal} do
      %{work: work, res: res} = in_two_files!()
      stopped!(principal, res, 3_000)

      browser = open!("/works/#{work}/play")
      settled!(browser, 1)

      [first, second] = sources(browser)

      assert holding(browser) == second

      Browser.click(browser, "#player-from-start")
      settled!(browser, 0)

      assert holding(browser) == first

      Browser.click(browser, "#player-play")

      Browser.await(browser, """
      #{medium()} return m.currentSrc.endsWith(arguments[0] ?? "#{second}") && !m.paused;
      """)

      # The end of the second is the end of the holding.
      Browser.await(browser, """
      return document.querySelector("#player-play").getAttribute("aria-label") === "Play";
      """)

      assert Browser.evaluate(browser, """
             return document.querySelector("#player-elapsed").textContent.trim();
             """) == "0:04"
    end
  end

  describe "§13.1. Where a person is reaches the deployment" do
    test "when they move it, and when they pause", %{principal: principal} do
      # Past the ten minutes §13.2 keeps a position in a film from, and moved past the two
      # it keeps none within.
      film = a_film!(duration: 700)
      browser = open!("/works/#{film.work}/play")
      settled!(browser, 0)

      # Opening it is not watching it.
      assert Events.positions_for(principal.id, film.res) == []

      # Two large steps, a minute each, and one small of ten seconds.
      Browser.type(browser, "#player-position", "")
      settled!(browser, 130)

      assert %{position: position, playing: false} = kept!(principal, film.res)
      assert_in_delta position, 130_000, 1_000

      Browser.click(browser, "#player-play")
      Browser.await(browser, "#{medium()} return !m.paused && m.currentTime > 131;")
      Browser.click(browser, "#player-play")

      Browser.await(browser, "#{medium()} return m.paused;")
      paused = Browser.evaluate(browser, "#{medium()} return m.currentTime;")

      eventually(fn ->
        %{position: held, playing: false} = kept!(principal, film.res)
        abs(held - paused * 1000) < 500
      end)
    end
  end

  describe "§12.4. The next one plays in the same player" do
    test "taking the offer starts it there, and leaves focus on the control that stops it" do
      [first, second] = a_series!()
      browser = open!("/works/#{first.work}/play")
      settled!(browser, 0)

      Browser.evaluate(browser, "window.was = document.querySelector('#player-medium')")

      Browser.click(browser, "#player-play")
      Browser.await_element(browser, "#player-offer-take")
      Browser.click(browser, "#player-offer-take")

      Browser.await_element(browser, "#player-transport-#{second.res}")

      Browser.await(browser, """
      #{medium()} return m === window.was && !m.paused && m.currentTime > 0.1;
      """)

      [source] = sources(browser)

      assert holding(browser) == source

      assert Browser.evaluate(browser, "return location.pathname;") ==
               "/works/#{second.work}/play"

      assert Browser.focused(browser) == {"button", "player-play"}
    end
  end

  describe "Play pressed on a film's row" do
    test "opens the player playing, at an address that does not ask again" do
      film = a_film!(duration: 20)
      browser = open!("/everything?category=film")

      Browser.click(browser, "#play-#{film.work}")
      Browser.await_element(browser, "#player-transport-#{film.res}")
      Browser.await(browser, "#{medium()} return !m.paused && m.currentTime > 0.1;")

      assert Browser.evaluate(browser, "return location.pathname + location.search;") ==
               "/works/#{film.work}/play"

      Browser.evaluate(browser, "history.back()")
      Browser.await(browser, ~s|return location.pathname === "/everything";|)
    end
  end

  describe "§12.3. Full screen is the picture with its controls" do
    test "the controls go with it, and say how to leave" do
      film = a_film!(duration: 20)
      browser = open!("/works/#{film.work}/play")
      settled!(browser, 0)

      Browser.click(browser, "#player-fullscreen")

      Browser.await(browser, """
      return document.fullscreenElement?.id === "player-stage";
      """)

      assert Browser.evaluate(browser, """
             return document.querySelector("#player-fullscreen").textContent.trim();
             """) == "Leave full screen"

      # Over the picture, at the foot of the screen, with all of them on it.
      controls = Browser.box(browser, "#player-transport-#{film.res}")
      picture = Browser.box(browser, "#player-picture")

      height = Browser.evaluate(browser, "return window.innerHeight;")

      assert controls["y"] + controls["height"] <= height
      assert controls["y"] > height / 2
      assert picture["height"] > height * 0.9

      Browser.click(browser, "#player-fullscreen")
      Browser.await(browser, "return document.fullscreenElement === null;")
    end

    # They go from over the picture once nobody is using them, and come back for a key.
    test "the controls leave a playing picture alone, and come back when used" do
      film = a_film!(duration: 20)
      browser = open!("/works/#{film.work}/play")
      settled!(browser, 0)

      hidden =
        ~s|document.querySelector("#player-transport-#{film.res}").classList.contains("opacity-0")|

      Browser.click(browser, "#player-fullscreen")
      Browser.await(browser, "return !!document.fullscreenElement;")
      Browser.click(browser, "#player-play")
      Browser.await(browser, "return #{hidden};")

      Browser.type(browser, "#player-position", "")
      Browser.await(browser, "return !#{hidden};")
    end
  end

  defp medium, do: ~s|const m = document.querySelector("#player-medium");|

  # The element there, with nothing left to load before it can play.
  defp settled!(browser, seconds) do
    Browser.await(browser, """
    #{medium()}
    return m.readyState >= 2 && !m.seeking && Math.abs(m.currentTime - #{seconds}) < 0.6;
    """)
  end

  defp holding(browser) do
    Browser.evaluate(browser, "#{medium()} return new URL(m.currentSrc).pathname;")
  end

  defp sources(browser) do
    Browser.evaluate(browser, """
    const parts = document.querySelector("[phx-hook=Player]").dataset.parts;
    return JSON.parse(parts).map((part) => part.src);
    """)
  end

  # A position as another of the person's devices left it. Written as a report would have
  # left it, since §13.2 keeps none in anything as short as these.
  defp stopped!(principal, res, position) do
    device = PrincipalFixtures.a_device(principal.id, "Living room television")

    Repo.insert!(%ResumePosition{
      principal_id: principal.id,
      device_id: device.id,
      res_id: res,
      position: position,
      unit: :millisecond,
      reported_at: DateTime.utc_now(),
      sequence: 1,
      playing: false
    })
  end

  defp kept!(principal, res) do
    eventually(fn -> Events.positions_for(principal.id, res) != [] end)
    [position] = Events.positions_for(principal.id, res)

    position
  end

  # What the page reports arrives after the page has moved on, so it is waited for.
  defp eventually(check, left \\ 50) do
    cond do
      check.() ->
        :ok

      left == 0 ->
        flunk("what the page reports did not arrive")

      true ->
        Process.sleep(100)
        eventually(check, left - 1)
    end
  end

  defp a_film!(opts) do
    inbox = IngestFixtures.inbox!()

    IngestFixtures.drop!(
      inbox,
      "#{IngestFixtures.unique_prefix()}/movies/Duck and Cover (1951).mkv",
      IngestFixtures.media!(:film, Keyword.put(opts, :audio, @sound))
    )

    [film] = placed!(inbox)

    film
  end

  defp a_series! do
    inbox = IngestFixtures.inbox!()
    prefix = IngestFixtures.unique_prefix()
    names = ["101 - Pilot.mkv", "102 - Square Peg.mkv"]

    for name <- names do
      IngestFixtures.drop!(
        inbox,
        "#{prefix}/Season 01/#{name}",
        IngestFixtures.media!(:film, duration: 2, audio: @sound)
      )
    end

    IngestFixtures.drop!(inbox, "#{prefix}/.plexmatch", """
    Title: Pinwheel
    Year: 1982
    Episode: S01E01: Season 01/101 - Pilot.mkv
    Episode: S01E02: Season 01/102 - Square Peg.mkv
    """)

    placed!(inbox)
  end

  # Two files of two seconds each, as one home video: what is under test is the sequence
  # and not the picture, and parts are what a reading is placed with.
  defp in_two_files! do
    inbox = IngestFixtures.inbox!()
    prefix = IngestFixtures.unique_prefix()

    for number <- 1..2 do
      IngestFixtures.drop!(
        inbox,
        "#{prefix}/#{number}.flac",
        IngestFixtures.media!(:flac,
          duration: 2,
          tags: %{
            "genre" => "Audiobook",
            "album" => "A birthday",
            "artist" => "Ada",
            "title" => "Tape #{number}",
            "track" => "#{number}/2"
          }
        )
      )
    end

    [holding | _same] = placed!(inbox)

    {:ok, _category} =
      Catalog.categorize(holding.work, Place.category_scheme(), "home_video", :local)

    holding
  end

  # What was dropped, placed and normalized, by the order of its paths.
  defp placed!(inbox) do
    ids = inbox |> IngestFixtures.acquire_settled!() |> IngestFixtures.acquired()
    IngestFixtures.place_all!(inbox)
    Normalize.normalize_due()

    ids
    |> Enum.map(&Ingest.get_acquisition!/1)
    |> Enum.filter(&(&1.media_class in [:video, :audio]))
    |> Enum.sort_by(& &1.inbox_path)
    |> Enum.map(fn acquisition ->
      res = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

      %{work: Catalog.work_of(res), res: res}
    end)
  end
end
