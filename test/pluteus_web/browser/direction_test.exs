defmodule PluteusWeb.Browser.DirectionTest do
  @moduledoc """
  A name takes its direction from its own script, and layout from the direction of the
  words around it, except a timeline ([spec-10] §7).

  What the markup carries is asserted wherever a sentence is; what only a browser shows is
  where the letters and the edges are drawn. A right-to-left name ending in punctuation is
  the case that tells: isolated, the mark is the name's and is drawn at its left; read into
  the sentence, it is the sentence's and lands at the right. The same words without the
  isolate are drawn beside the page's own, so the measure is shown to tell the two apart.

  Layout is measured by turning the document's direction round where it stands: the
  rail's edge and the current mode's mark change sides, and the transport's clocks do not.
  """

  use PluteusWeb.BrowserCase

  alias Pluteus.Actor
  alias Pluteus.Ingest.Credits

  @name "שלום!"

  test "§7. A right-to-left name in a row's line keeps its punctuation on its own side",
       %{principal: principal} do
    release = holding!(principal.id, "Songs", "album")

    :ok =
      Actor.as(principal.id, fn ->
        Credits.record({:work, release}, :artist, [{@name, nil}])
      end)

    browser = open!("/everything?category=album")
    Browser.await_element(browser, "#row-#{release}")

    %{"isolated" => isolated, "page" => page, "bare" => bare} =
      Browser.evaluate(
        browser,
        """
        const [id, name] = arguments;
        const row = document.querySelector("#row-" + id);
        const walker = document.createTreeWalker(row, NodeFilter.SHOW_TEXT);
        let node = walker.nextNode();
        while (node && !node.data.includes(name)) node = walker.nextNode();

        const left = (text, at) => {
          const range = document.createRange();
          range.setStart(text, at);
          range.setEnd(text, at + 1);
          return range.getBoundingClientRect().left;
        };

        const drawn = (text) => ({
          mark: left(text, text.data.indexOf("!")),
          letter: left(text, text.data.indexOf("ש"))
        });

        const open = String.fromCodePoint(0x2068);
        const close = String.fromCodePoint(0x2069);
        const words = document.createElement("p");
        words.textContent = node.data.split(open).join("").split(close).join("");
        node.parentElement.after(words);

        return {
          isolated: node.data.includes(open + name + close),
          page: drawn(node),
          bare: drawn(words.firstChild)
        };
        """,
        [release, @name]
      )

    assert isolated, "the row's line does not isolate the name it carries"

    assert bare["mark"] > bare["letter"],
           "without the isolate the mark was not drawn after the name, so the measure " <>
             "tells nothing: #{inspect(bare)}"

    assert page["mark"] < page["letter"],
           "the name's punctuation was drawn on the sentence's side: #{inspect(page)}"
  end

  test "§7. A right-to-left name standing alone is drawn in its own direction",
       %{principal: principal} do
    release = holding!(principal.id, "Songs", "album")

    :ok =
      Actor.as(principal.id, fn ->
        Credits.record({:work, release}, :artist, [{@name, nil}])
      end)

    artist = Credits.artist_for(@name, nil).id
    browser = open!("/artists/#{artist}")
    Browser.await_element(browser, "#agent-name")

    %{"direction" => direction, "mark" => mark, "letter" => letter} =
      Browser.evaluate(browser, """
      const heading = document.querySelector("#agent-name");
      const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
      let node = walker.nextNode();
      while (node && !node.data.includes("ש")) node = walker.nextNode();

      const left = (at) => {
        const range = document.createRange();
        range.setStart(node, at);
        range.setEnd(node, at + 1);
        return range.getBoundingClientRect().left;
      };

      return {
        direction: getComputedStyle(heading).direction,
        mark: left(node.data.indexOf("!")),
        letter: left(node.data.indexOf("ש"))
      };
      """)

    assert direction == "rtl"
    assert mark < letter, "the heading drew the name's punctuation after it"
  end

  describe "§7. Layout follows the direction of the words, and a timeline does not" do
    setup do
      %{release: a_release!()}
    end

    test "in a right-to-left document the rail's edge and the current mode's mark change " <>
           "sides, and the clocks stay either side of the slider as time runs",
         %{release: release} do
      browser = playing!(release)

      measured = fn ->
        Browser.evaluate(browser, """
        const rail = getComputedStyle(document.querySelector("#rail"));
        const current = getComputedStyle(document.querySelector("[aria-current=page][id^=mode-]"));
        const box = (selector) => document.querySelector(selector).getBoundingClientRect();

        return {
          rail: [parseFloat(rail.borderLeftWidth), parseFloat(rail.borderRightWidth)],
          current: [parseFloat(current.borderLeftWidth), parseFloat(current.borderRightWidth)],
          rail_left: box("#rail").left,
          surface_left: box("#surface").left,
          elapsed: box("#transport-elapsed").left,
          slider: box("#transport-position").left
        };
        """)
      end

      ltr = measured.()
      Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)
      rtl = measured.()

      # [left, right] widths: the rail's edge is at its end, the current mode's at its start.
      [none, edge] = ltr["rail"]
      assert none == 0 and edge > 0
      assert rtl["rail"] == [edge, 0]

      [mark, none] = ltr["current"]
      assert none == 0 and mark > 0
      assert rtl["current"] == [0, mark]

      assert ltr["rail_left"] < ltr["surface_left"]
      assert rtl["rail_left"] > rtl["surface_left"], "the rail stayed on the left"

      assert ltr["elapsed"] < ltr["slider"]
      assert rtl["elapsed"] < rtl["slider"], "the timeline was turned round with the words"
    end

    test "A.8.9. a glyph that points along the line is drawn turned round, and the " <>
           "transport's are not",
         %{release: release} do
      browser = playing!(release)
      Browser.evaluate(browser, ~s|document.documentElement.dir = "rtl"; return true;|)

      # The stylesheet's mirroring, on the class `PluteusWeb.Icon` gives a traversal
      # chevron, beside a transport glyph the page drew itself.
      %{"pointing" => pointing, "next" => next} =
        Browser.evaluate(browser, """
        const glyph = document.createElementNS("http://www.w3.org/2000/svg", "svg");
        glyph.setAttribute("class", "rtl:-scale-x-100 size-5");
        document.querySelector("#surface").append(glyph);
        const next = document.querySelector("#transport-next svg");

        return {
          pointing: getComputedStyle(glyph).transform + " " + getComputedStyle(glyph).scale,
          next: getComputedStyle(next).transform + " " + getComputedStyle(next).scale
        };
        """)

      assert pointing =~ "-1", "the chevron's class drew nothing turned round: #{pointing}"
      refute next =~ "-1", "the transport's next glyph turned round: #{next}"
    end
  end
end
