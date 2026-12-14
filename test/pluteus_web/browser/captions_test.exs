defmodule PluteusWeb.Browser.CaptionsTest do
  @moduledoc """
  Subtitles as a browser draws them over the picture ([spec-10] §17.4).
  """

  use PluteusWeb.BrowserCase

  alias Pluteus.IngestFixtures
  alias Pluteus.Preferences
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.SeriesFixtures
  alias Pluteus.Storage

  # On a picture of 1000 by 500: one line at the foot from 2 to 4 seconds, one at a point
  # near the top from 3 to 5, one along the top edge from 6 to 8.
  @script """
  [Script Info]
  ScriptType: v4.00+
  PlayResX: 1000
  PlayResY: 500

  [V4+ Styles]
  Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
  Style: Default,Arial,50,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

  [Events]
  Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
  Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Mind {\\i1}the{\\i0} gap
  Dialogue: 0,0:00:03.00,0:00:05.00,Default,,0,0,0,,{\\an7\\pos(250,100)}Station
  Dialogue: 0,0:00:06.00,0:00:08.00,Default,,0,0,0,,{\\an8}Elsewhere
  """

  setup %{principal: principal} do
    {:ok, _set} = Preferences.set(principal.id, "subtitle_visibility", "on")

    :ok
  end

  test "a line is drawn while it is said, where the file puts it" do
    browser = watching!()

    at!(browser, 1)
    assert said(browser) == %{"top" => "", "bottom" => "", "placed" => ""}

    at!(browser, 2.5)
    drawn!(browser, "bottom", "Mind the gap")

    assert Browser.evaluate(browser, """
           return document.querySelector("#player-captions-cues i").textContent;
           """) == "the"

    at!(browser, 3.5)
    drawn!(browser, "placed", "Station")
    assert said(browser)["bottom"] == "Mind the gap"

    at!(browser, 6.5)
    drawn!(browser, "top", "Elsewhere")
    assert %{"bottom" => "", "placed" => ""} = said(browser)

    at!(browser, 9)
    drawn!(browser, "top", "")
  end

  test "lines come and go as it plays" do
    browser = watching!()

    at!(browser, 1.5)
    Browser.click(browser, "#player-play")
    drawn!(browser, "bottom", "Mind the gap")
    Browser.await(browser, "return #{text("bottom")} === '' && !#{medium()}.paused;")
    assert Browser.evaluate(browser, "return #{medium()}.currentTime;") < 4.5
  end

  test "each is inside the picture, the placed one at its point and the rest clear of it" do
    browser = watching!()
    at!(browser, 3.5)
    drawn!(browser, "placed", "Station")

    picture = Browser.box(browser, "#player-medium")
    station = Browser.box(browser, "[data-cues=placed] span")
    gap = Browser.box(browser, "[data-cues=bottom] span")

    assert_in_delta station["x"] - picture["x"], picture["width"] / 4, 3
    assert_in_delta station["y"] - picture["y"], picture["height"] / 5, 3

    assert_in_delta gap["y"] + gap["height"],
                    picture["y"] + picture["height"] * 0.96,
                    3

    assert_in_delta gap["x"] + gap["width"] / 2, picture["x"] + picture["width"] / 2, 3
  end

  test "the transport turns them off and on, and the setting says the same" do
    browser = watching!()
    at!(browser, 2.5)
    drawn!(browser, "bottom", "Mind the gap")
    assert pressed(browser) == "true"

    Browser.click(browser, "#player-captions-toggle")
    drawn!(browser, "bottom", "")
    assert pressed(browser) == "false"

    Browser.await_element(
      browser,
      ~s|[phx-value-key="subtitle_visibility"][value="off"][aria-pressed="true"]|
    )

    Browser.click(browser, "#player-captions-toggle")
    drawn!(browser, "bottom", "Mind the gap")
    assert pressed(browser) == "true"
  end

  test "the toggle is unavailable where there are none" do
    browser = watching!([])

    assert Browser.evaluate(browser, """
           const toggle = document.querySelector("#player-captions-toggle");
           return [toggle.disabled, toggle.getAttribute("aria-label")];
           """) == [true, "Subtitles: none to show"]
  end

  test "a change to how they look is shown on the line nearest to here, for a while" do
    browser = watching!()
    at!(browser, 1)

    Browser.click(browser, ~s|[phx-value-key="caption_ground"][value="none"]|)
    drawn!(browser, "bottom", "Mind the gap")

    assert Browser.evaluate(browser, """
           return getComputedStyle(document.querySelector("[data-cues=bottom] span"))
             .backgroundColor;
           """) == "rgba(0, 0, 0, 0)"

    drawn!(browser, "bottom", "")
  end

  test "a size the person asks for is the size drawn" do
    browser = watching!()
    at!(browser, 2.5)
    drawn!(browser, "bottom", "Mind the gap")
    before = size(browser)

    Browser.click(browser, "#preference-caption_size-more")
    Browser.await(browser, "return #{size()} > #{before};")

    assert_in_delta size(browser), before * 1.1, 0.5
  end

  test "another track is drawn in place of the first as soon as it is chosen" do
    other = String.replace(@script, "Mind {\\i1}the{\\i0} gap", "Attention à la marche")
    browser = watching!([{"eng", "default", @script}, {"fre", nil, other}])
    at!(browser, 2.5)
    drawn!(browser, "bottom", "Mind the gap")

    Browser.click(browser, "#player-subtitles-3")
    drawn!(browser, "bottom", "Attention à la marche")
  end

  test "in full screen they keep to the picture and clear of the controls over it" do
    browser = watching!()
    at!(browser, 2.5)
    drawn!(browser, "bottom", "Mind the gap")

    Browser.click(browser, "#player-fullscreen")
    Browser.await(browser, "return !!document.fullscreenElement;")

    Browser.await(browser, """
    const line = document.querySelector("[data-cues=bottom] span").getBoundingClientRect();
    const controls = document.querySelector("[phx-hook=Player]").getBoundingClientRect();
    return line.bottom <= controls.top && line.top > window.innerHeight / 2;
    """)

    # The picture is 4 by 3, so a wide screen leaves a band at either side of it.
    room = Browser.box(browser, "#player-captions-cues")
    assert_in_delta room["width"] / room["height"], 4 / 3, 0.01
  end

  # Matroska keeps the time a recording began at.
  test "a video whose times begin late has its lines in step with it" do
    browser = watching!([{"eng", "default", @script}], starting_at: 5)

    Browser.click(browser, "#player-play")
    drawn!(browser, "bottom", "Mind the gap")

    assert_in_delta Browser.evaluate(browser, "return #{medium()}.currentTime;"), 7.0, 0.5
  end

  defp watching!(subtitles \\ [{"eng", "default", @script}], opts \\ []) do
    inbox = IngestFixtures.inbox!()

    IngestFixtures.drop!(
      inbox,
      "#{IngestFixtures.unique_prefix()}/home video/duck.mkv",
      IngestFixtures.media!(
        :film,
        [duration: 10, audio: [{"eng", "aac", nil}], subtitles: subtitles] ++ opts
      )
    )

    [film] = SeriesFixtures.placed!(inbox)

    if subtitles != [] do
      {:ok, _made} = Generate.run(film.res, "text-track", 0)

      on_exit(fn -> Enum.each(0..1, &forget(film, &1)) end)
    end

    browser = open!("/works/#{film.work}/play")
    Browser.await(browser, "return #{medium()}.readyState >= 2;")

    browser
  end

  defp forget(film, ordinal),
    do: Storage.delete(Presentation.location_for(film.res, "text-track", ordinal, "vtt"))

  defp medium, do: ~s|document.querySelector("#player-medium")|

  defp text(where),
    do: ~s|document.querySelector("[data-cues=#{where}]").textContent.trim()|

  defp at!(browser, seconds) do
    Browser.evaluate(browser, "#{medium()}.currentTime = arguments[0];", [seconds])
    Browser.await(browser, "const m = #{medium()}; return !m.seeking && m.readyState >= 2;")
  end

  defp drawn!(browser, where, said),
    do: Browser.await(browser, "return #{text(where)} === #{Jason.encode!(said)};")

  defp said(browser) do
    Browser.evaluate(browser, """
    return {top: #{text("top")}, bottom: #{text("bottom")}, placed: #{text("placed")}};
    """)
  end

  defp pressed(browser) do
    Browser.evaluate(browser, """
    return document.querySelector("#player-captions-toggle").getAttribute("aria-pressed");
    """)
  end

  defp size do
    ~s|parseFloat(getComputedStyle(document.querySelector("[data-cues=bottom] span")).fontSize)|
  end

  defp size(browser), do: Browser.evaluate(browser, "return #{size()};")
end
