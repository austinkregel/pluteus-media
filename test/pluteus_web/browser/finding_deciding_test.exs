defmodule PluteusWeb.Browser.FindingDecidingTest do
  @moduledoc "A place held twice and a pair in a browser: width, focus, announcements, colour and direction."

  use PluteusWeb.BrowserCase

  import Pluteus.HeldTwiceFixtures

  alias Pluteus.Actor
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Sets
  alias Pluteus.Ingest.Credits
  alias Pluteus.Principals

  @long "The Lantern-Keeper’s Second Winter at Llanfairpwllgwyngyllgogerychwyrndrobwll (Remastered)"

  @cut_off """
  const shell = document.querySelector("#shell");
  const drawn = [...shell.querySelectorAll("*")].filter((e) => {
    const r = e.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== "hidden" &&
      !e.closest(".sr-only");
  });
  return {
    drawn: drawn.length,
    cut: drawn
      .filter((e) => {
        const r = e.getBoundingClientRect();
        return r.right > window.innerWidth + 0.5 || r.left < -0.5;
      })
      .map((e) => (e.id || e.tagName) + " in " + (e.closest("[id]") || {}).id)
  };
  """

  setup %{principal: principal} do
    _system = Principals.system!()

    Actor.as(principal.id, fn ->
      long = series!(@long)
      short = series!("Copper Tides")

      for season <- 1..2, number <- 1..4, series <- [long, short] do
        title = if series == long, do: @long, else: "Tide #{number}"
        folder = if series == long, do: "Long#{String.duplicate("g", 60)}", else: "Short"
        size = if series == long, do: 2_000_000, else: 1_000

        episode!(series, {season, number}, title, "shows/#{folder}/#{season}/#{number}.mkv",
          bytes: "#{folder} #{number}",
          size: size
        )
      end

      Dedup.detect()

      for {one, other} <- [{@long, @long <> " (live)"}, {"Undertow", "Undertow (demo)"}] do
        {:ok, _pair} = Dedup.propose(song!(one), song!(other), principal.id)
      end
    end)

    :ok = Actor.set("")
    %{places: places} = Sets.places(%Profile{})
    [first, second] = Enum.map(places, & &1.key)
    [pair, next] = Enum.map(Sets.pairs(), & &1.id)

    %{
      place: "/findings/copies/#{first}",
      next_place: "/findings/copies/#{second}",
      side: hd(hd(places).sides).key,
      pair: pair,
      next_pair: next
    }
  end

  test "§4.2. Nothing of a place or a pair is cut off at 320 CSS pixels", context do
    for path <- [context.place, "/findings/pairs/#{context.pair}"] do
      browser = calculated!(path, width: 320, height: 640)

      %{"drawn" => drawn, "cut" => cut} = Browser.evaluate(browser, @cut_off)
      assert drawn > 0, "nothing was drawn, so this asserts nothing"
      assert cut == [], "#{path} is cut off at 320px: #{inspect(cut)}"
    end
  end

  test "§17.7 every focusable has an id, and no id is used twice", context do
    for path <- [context.place, "/findings/pairs/#{context.pair}"] do
      browser = calculated!(path)
      assert unidentified(browser) == []

      assert Browser.evaluate(browser, """
             const ids = [...document.querySelectorAll("[id]")].map((e) => e.id);
             return ids.filter((id, at) => ids.indexOf(id) !== at);
             """) == []
    end
  end

  test "§17.7 by keyboard a place is decided, and focus and the announcement move to what was done",
       context do
    browser = calculated!(context.place)
    Browser.type(browser, "#keep-#{context.side}", " ")
    Browser.await(browser, ~s|return !document.querySelector("#copies-decide").disabled|)
    Browser.press(browser, "#copies-decide")

    Browser.await_element(browser, "#last-decided")
    assert at(browser) == context.next_place
    assert Browser.focused(browser) == {"div", "last-decided"}
    assert announced(browser) == said(browser)
    calculated(browser)
  end

  test "§17.7 by keyboard a pair is decided, and focus and the announcement move to what was done",
       context do
    browser = open!("/findings/pairs/#{context.pair}")
    Browser.type(browser, "#level-#{context.pair}-same_work", " ")
    Browser.await(browser, ~s|return !document.querySelector("#decide-#{context.pair}").disabled|)

    assert Browser.focused(browser) == {"input", "level-#{context.pair}-same_work"}
    Browser.press(browser, "#decide-#{context.pair}")

    Browser.await_element(browser, "#last-decided")
    assert at(browser) == "/findings/pairs/#{context.next_pair}"
    assert Browser.focused(browser) == {"div", "last-decided"}
    assert announced(browser) == said(browser)
  end

  test "§17.7 going to the next keeps focus on what goes there", context do
    browser = calculated!(context.place)
    Browser.press(browser, "#copies-skip")
    Browser.await(browser, ~s|return location.pathname === "#{context.next_place}"|)
    Browser.await(browser, ~s|return document.activeElement.id === "copies-skip"|)
    calculated(browser)
  end

  test "A.2.6 under forced colours the level chosen is marked by more than its ground", context do
    browser = open!("/findings/pairs/#{context.pair}")
    Browser.emulate_media(browser, %{"forced-colors" => "active"})
    Browser.click(browser, "#level-#{context.pair}-same_work")

    Browser.await(browser, """
    const row = document.querySelector("#level-#{context.pair}-same_work-row");
    return parseFloat(getComputedStyle(row).borderInlineStartWidth) > 0;
    """)
  end

  test "§7. Right to left, the first of a pair stands on the right", context do
    browser = open!("/findings/pairs/#{context.pair}")
    Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)

    assert Browser.evaluate(browser, """
           const [first, second] = document.querySelectorAll("[id^=half-][id$=-called]");
           return first.getBoundingClientRect().left > second.getBoundingClientRect().left;
           """)
  end

  test "§7. Right to left, a choice's label begins beside its button, as what it says does",
       context do
    browser = open!("/findings/pairs/#{context.pair}")
    Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)

    assert Browser.evaluate(browser, """
           const button = document.querySelector("#level-#{context.pair}-distinct");
           const words = document.querySelector("label[for=level-#{context.pair}-distinct] [dir=auto]");
           return button.getBoundingClientRect().left - words.getBoundingClientRect().right < 24;
           """)
  end

  defp calculated!(path, options \\ []), do: path |> open!(options) |> calculated()

  defp calculated(browser) do
    Browser.await(browser, ~s|return !document.body.textContent.includes("Calculating")|)
    browser
  end

  defp at(browser), do: Browser.evaluate(browser, "return location.pathname")

  defp said(browser) do
    Browser.evaluate(
      browser,
      ~s|return document.querySelector("#last-decided p").textContent.trim()|
    )
  end

  defp announced(browser) do
    Browser.evaluate(
      browser,
      ~s|return document.querySelector("#shell-announcement").textContent.trim()|
    )
  end

  defp song!(title) do
    song =
      held!(title, "music_recording", "music/#{title}.flac",
        bytes: title,
        media_class: :audio,
        format: "fmt/279"
      )

    :ok =
      Credits.record({:work, song.work}, :artist, [{"Wolfeschlegelsteinhausenbergerdorff", nil}])

    song.holding
  end
end
