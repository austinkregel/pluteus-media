defmodule PluteusWeb.Browser.FindingRecordingsTest do
  @moduledoc "The damaged recordings in a browser: width, focus, announcements, colour and direction."

  use PluteusWeb.BrowserCase

  import Pluteus.HeldTwiceFixtures, only: [album!: 1]
  import Pluteus.RecordingFixtures

  alias Pluteus.Actor
  alias Pluteus.Findings.Recordings
  alias Pluteus.Principals

  @short "recording_cut_short"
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

    made =
      Actor.as(principal.id, fn ->
        album = album!("Lantern Bay")
        other = album!(@long)

        for n <- 1..3,
            do: cut_short!(album, n, "T#{n}", "music/Wren/Bay/#{n}.flac", {n * 600, 60_000})

        alone = cut_short!(other, 1, @long, "music/Wren/Far/1.flac", {30_000, 60_000})
        credited!(alone.held.work, :artist, "Wolfeschlegelsteinhausenbergerdorff Ensemble")
        partly_unwritten!(other, 2, "Ebb", "music/Wren/Gap/1.mp3", 14_000)
        misplaced!(other, 3, "Moor", "music/Wren/Moor/1.mp3", 200_000)
        alone
      end)

    [%{key: key}] = Enum.filter(Recordings.folders(@short), &(&1.count == 3))
    %{folder: "#folder-#{@short}-#{key}", row: "#recording-#{made.finding.id}"}
  end

  test "§4.2. Nothing is cut off at 320 CSS pixels, with a folder and a menu open", context do
    browser = open!("/findings/recordings", width: 320, height: 640)

    Browser.press(browser, "#{context.folder}-toggle")
    Browser.await_element(browser, "#{context.folder}-recordings li")
    Browser.press(browser, "#{context.row}-menu-summary")
    Browser.await(browser, ~s|return document.querySelector("#{context.row}-menu").open|)

    %{"drawn" => drawn, "cut" => cut} = Browser.evaluate(browser, @cut_off)
    assert drawn > 0, "nothing was drawn, so this asserts nothing"
    assert cut == [], "cut off at 320px: #{inspect(cut)}"
  end

  test "§17.7 every focusable has an id, and no id is used twice", context do
    browser = open!("/findings/recordings")
    Browser.click(browser, "#{context.folder}-toggle")
    Browser.await_element(browser, "#{context.folder}-recordings li")

    assert unidentified(browser) == []

    assert Browser.evaluate(browser, """
           const ids = [...document.querySelectorAll("[id]")].map((e) => e.id);
           return ids.filter((id, at) => ids.indexOf(id) !== at);
           """) == []
  end

  test "§17.7 by keyboard a recording is set aside, focus moves on and the outcome is announced",
       context do
    browser = open!("/findings/recordings")

    Browser.press(browser, "#{context.row}-menu-summary")
    Browser.await(browser, ~s|return document.querySelector("#{context.row}-menu").open|)
    Browser.press(browser, "#{context.row}-set-aside")

    Browser.await(browser, ~s|return !document.querySelector("#{context.row}")|)
    Browser.await_element(browser, "#recordings-notice")

    assert Browser.evaluate(
             browser,
             ~s|return document.querySelector("#shell-announcement").textContent.trim()|
           ) == "1 set aside"

    {tag, id} = Browser.focused(browser)
    refute tag == "body", "focus fell to the document after the recording was set aside"
    refute id == ""
  end

  test "§17.7 opening a folder keeps focus on what opened it", context do
    browser = open!("/findings/recordings")
    Browser.press(browser, "#{context.folder}-toggle")
    Browser.await_element(browser, "#{context.folder}-recordings li")

    "#" <> id = "#{context.folder}-toggle"
    assert {"button", ^id} = Browser.focused(browser)
  end

  test "A.2.6 what plays and what is missing are told apart under forced colours", context do
    browser = open!("/findings/recordings")
    Browser.emulate_media(browser, %{"forced-colors" => "active"})

    %{"plays" => plays, "missing" => missing, "edge" => edge} =
      Browser.evaluate(browser, """
      const [plays, missing] = document.querySelector("#{context.row}-bar").children;
      const style = getComputedStyle(missing);
      return {
        plays: getComputedStyle(plays).backgroundColor,
        missing: style.backgroundColor,
        edge: parseFloat(style.borderTopWidth)
      };
      """)

    assert plays != missing
    assert edge > 0, "what is missing is not outlined"
  end

  test "§7. The bar fills from the side its words start on", context do
    browser = open!("/findings/recordings")

    first = fn ->
      Browser.evaluate(browser, """
      const [plays, missing] = document.querySelector("#{context.row}-bar").children;
      return plays.getBoundingClientRect().left < missing.getBoundingClientRect().left;
      """)
    end

    assert first.()
    Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)
    refute first.()
  end

  test "§7. In a right-to-left document a folder's name keeps to the side its line starts on",
       context do
    browser = open!("/findings/recordings")
    Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)

    assert Browser.evaluate(browser, """
           const right = (e) => e.getBoundingClientRect().right;
           const name = document.querySelector("#{context.folder}-name");
           return Math.abs(right(name.querySelector("bdi")) - right(name)) < 1;
           """)
  end
end
