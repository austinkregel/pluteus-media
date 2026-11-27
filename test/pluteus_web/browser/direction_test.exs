defmodule PluteusWeb.Browser.DirectionTest do
  @moduledoc """
  A name set among the interface's own words takes its direction from its own script
  ([spec-10] §7).

  What the markup carries is asserted wherever a sentence is; what only a browser shows is
  where the letters are drawn. A right-to-left name ending in punctuation is the case that
  tells: isolated, the mark is the name's and is drawn at its left; read into the sentence,
  it is the sentence's and lands at the right. The same words without the isolate are
  drawn beside the page's own, so the measure is shown to tell the two apart.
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
end
