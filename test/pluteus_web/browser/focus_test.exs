defmodule PluteusWeb.Browser.FocusTest do
  @moduledoc "Every focusable carries the identity focus restoration needs."

  use PluteusWeb.BrowserCase

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Presentation.Generate
  alias Pluteus.Reading
  alias Pluteus.Storage

  describe "41. Every surface's focusables carry the identity the restoration turns on" do
    test "the player" do
      film = placed!("home video/#{unique_prefix()}/duck.mkv", media!(:film))

      assert_identified(open!("/works/#{film}/play"))
    end

    test "the viewer" do
      photograph = placed!("photos/#{unique_prefix()}/IMG_0001.png", media!(:png))

      assert_identified(open!("/works/#{photograph}/view"))
    end

    test "the reader" do
      pages = for n <- 1..3, do: {"page-#{n}.png", comic_page(n)}
      comic = placed!("#{unique_prefix()}/Excitebike Weekly 001.cbz", cbz(pages))

      assert_identified(open!("/works/#{comic}/read"))
    end

    test "the reader of a document" do
      letters = placed!("#{unique_prefix()}/letters.txt", "Dear Ada\n\fand Thomas\n")
      generated!(letters, Reading.profile())

      assert_identified(open!("/works/#{letters}/read"))
    end

    test "an entity page" do
      film = placed!("home video/#{unique_prefix()}/duck.mkv", media!(:film))

      assert_identified(open!("/works/#{film}"))
    end

    test "the findings surface" do
      finding =
        Ingest.record_finding(%{
          stage: :normalize,
          kind: "text_is_not_utf8",
          permanent: false,
          detail: %{},
          location: "a6/89/#{Ecto.UUID.generate()}",
          recorded_at: DateTime.utc_now()
        })

      kind = "/findings/kinds/#{finding.kind}"

      for path <- ["/findings", kind, "#{kind}?finding=#{finding.id}"],
          do: assert_identified(open!(path))
    end
  end

  describe "41. §17.7 Every focusable carries the identity the restoration turns on" do
    test "no focusable in the shell is without an id", %{principal: principal} do
      holding!(principal.id, "a letter", "document")
      holding!(principal.id, "a record", "album")

      browser = open!("/everything?category=album,document")

      found = unidentified(browser)

      assert found == [],
             "#{length(found)} focusable element(s) carry no id:\n" <>
               Enum.map_join(found, "\n", &"  #{&1}")
    end

    test "no two elements in the document share an id" do
      browser = playing!(a_release!())

      Browser.click(browser, "#transport-queue-toggle")
      Browser.await(browser, ~s|return !!document.querySelector("#transport-queue li button")|)

      %{"ids" => ids, "shared" => shared} =
        Browser.evaluate(browser, """
        const ids = [...document.querySelectorAll("[id]")].map((e) => e.id);
        const seen = new Set();
        const shared = new Set();
        for (const id of ids) { if (seen.has(id)) shared.add(id); seen.add(id); }
        return {ids: ids.length, shared: [...shared]};
        """)

      assert ids > 0, "the document carries no ids, so this asserts nothing"
      assert Browser.showing?(browser, "#narrowed-category-album")
      assert shared == [], "these ids are carried by more than one element: #{inspect(shared)}"
    end

    test "an element that survives a patch keeps focus", %{principal: principal} do
      holding!(principal.id, "a letter", "document")

      browser = open!("/everything?category=document")

      Browser.focus(browser, "#mode-everything")
      assert {_tag, "mode-everything"} = Browser.focused(browser)

      Browser.evaluate(browser, """
      document.querySelector("#narrowed-category-document").click();
      return true;
      """)

      Browser.await(browser, "return window.location.search === ''")

      assert {_tag, "mode-everything"} = Browser.focused(browser)
    end

    test "where the focused element is gone, focus moves on rather than being lost",
         %{principal: principal} do
      holding!(principal.id, "a letter", "document")

      browser = open!("/everything?category=document")

      Browser.focus(browser, "#narrowed-category-document")
      assert {_tag, "narrowed-category-document"} = Browser.focused(browser)

      Browser.click(browser, "#narrowed-category-document")
      Browser.await(browser, "return window.location.search === ''")

      {tag, id} = Browser.focused(browser)

      refute tag == "body",
             "focus fell to the document after the focused element was removed"

      refute id == "",
             "focus landed on something carrying no identity, so the next patch loses it"
    end

    test "a route change keeps focus on an element the new surface also carries" do
      browser = open!("/everything")

      Browser.focus(browser, "#mode-people")
      Browser.press(browser, "#mode-people")
      Browser.await(browser, "return window.location.pathname === '/people'")
      Browser.await(browser, "return window.liveSocket.main.isConnected()")

      assert {_tag, "mode-people"} = Browser.focused(browser)
    end

    test "a route change away from the pressed element moves focus on rather than losing it",
         %{principal: principal} do
      work = holding!(principal.id, "a letter", "document")

      browser = open!("/everything?category=document")

      Browser.press(browser, "#row-#{work}")
      Browser.await(browser, "return window.location.pathname === '/works/#{work}/read'")
      Browser.await(browser, "return window.liveSocket.main.isConnected()")

      {tag, id} = Browser.focused(browser)

      refute tag == "body", "focus fell to the document after the route change"
      refute id == "", "focus landed on something carrying no identity"
    end

    test "a reconnection keeps focus where it was" do
      browser = open!("/everything")

      Browser.focus(browser, "#mode-everything")

      Browser.evaluate(browser, "window.liveSocket.disconnect(); return true;")
      Browser.await(browser, "return !window.liveSocket.main.isConnected()")
      Browser.evaluate(browser, "window.liveSocket.connect(); return true;")
      Browser.await(browser, "return window.liveSocket.main.isConnected()")

      assert {_tag, "mode-everything"} = Browser.focused(browser)
    end

    test "the identity is the thing addressed, not where it sits", %{principal: principal} do
      work = holding!(principal.id, "a letter", "document")

      browser = open!("/everything?category=document")

      assert Browser.showing?(browser, "#row-#{work}")
      assert Browser.showing?(browser, "#narrowed-category-document")
      assert Browser.showing?(browser, "#mode-everything")
    end
  end

  defp assert_identified(browser) do
    found = unidentified(browser)

    assert found == [],
           "#{length(found)} focusable element(s) carry no id:\n" <>
             Enum.map_join(found, "\n", &"  #{&1}")
  end

  defp generated!(work, profile) do
    [expression | _rest] = Catalog.expressions_of(work)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    {:ok, made} = Generate.run(manifestation.id, profile)
    on_exit(fn -> Storage.delete(made.location) end)
  end

  defp placed!(path, bytes) do
    inbox = inbox!()
    drop!(inbox, path, bytes)

    [id] = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
    Normalize.normalize_due()

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end
end
