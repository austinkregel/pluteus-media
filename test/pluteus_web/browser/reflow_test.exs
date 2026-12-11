defmodule PluteusWeb.Browser.ReflowTest do
  @moduledoc """
  The interface is complete at 320 CSS pixels ([spec-10] §4.2, through WCAG 2.2 §1.4.10).

  The shell is `overflow-hidden`, so a control laid out past the viewport's edge is not
  scrolled to: it is cut off, and nothing reaches it. The one exception is a container
  that scrolls along that axis itself — the tab bar, which carries every mode and scrolls
  rather than choosing four of them — where an element beyond the edge is one swipe away.

  So what is measured is every element in the shell that ends past the edge with no
  scrolling container between it and the shell, against a release actually playing, which
  is when the transport draws all of its controls.
  """

  use PluteusWeb.BrowserCase

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.IngestFixtures
  alias Pluteus.Repo

  @cut_off """
  const width = window.innerWidth;
  const shell = document.querySelector("#shell");
  const scrolls = (e) => {
    for (let a = e.parentElement; a && a !== shell; a = a.parentElement) {
      const x = getComputedStyle(a).overflowX;
      if ((x === "auto" || x === "scroll") && a.scrollWidth > a.clientWidth) return true;
    }
    return false;
  };
  const named = (e) => e.id ? "#" + e.id : e.tagName.toLowerCase() +
    (e.closest("[id]") ? " in #" + e.closest("[id]").id : "");
  // Text hidden from sight and kept for a screen reader is clipped to one pixel by design:
  // it is laid out at its full length, which a sighted reader never sees and a screen
  // reader reads whole, so it is not cut off from anyone.
  const drawn = [...shell.querySelectorAll("*")].filter((e) => {
    const r = e.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== "hidden" &&
      !e.closest(".sr-only");
  });
  return {
    drawn: drawn.length,
    cut: drawn
      .filter((e) => e.getBoundingClientRect().right > width + 0.5 && !scrolls(e))
      .map((e) => named(e) + " to " + Math.round(e.getBoundingClientRect().right))
  };
  """

  describe "§4.2. Complete at 320 CSS pixels" do
    test "nothing in the shell is cut off past the viewport's edge while music plays" do
      release = a_release!()
      browser = open!("/everything?category=album", width: 320, height: 640)

      Browser.click(browser, "#play-#{release}")
      begun!(browser)

      assert_nothing_cut_off(browser)

      # §12.3 asks for volume on the transport, and a phone is where it is most needed.
      %{"x" => x, "width" => width, "height" => height} =
        Browser.box(browser, "#transport-volume")

      assert width > 0 and height >= 48, "the volume is not drawn at a target's size"
      assert x >= 0 and x + width <= 320, "the volume runs past the edge"
    end

    test "at a phone's width the controls are one line and the bar leaves the page its room" do
      release = a_release!()
      browser = open!("/everything?category=album", width: 390, height: 844)

      Browser.click(browser, "#play-#{release}")
      begun!(browser)

      %{"y" => first} = Browser.box(browser, "#transport-previous")
      %{"y" => last} = Browser.box(browser, "#transport-queue-toggle")
      %{"y" => volume} = Browser.box(browser, "#transport-volume")
      %{"y" => named} = Browser.box(browser, "#transport-standing")
      %{"height" => height} = Browser.box(browser, "#transport")

      assert first == last, "the queue control sits on a line of its own"
      assert volume == named, "the volume is not on the line with what is playing"
      assert height <= 220, "the bar takes #{height}px of 844"
      assert_nothing_cut_off(browser)
    end

    test "nor while spoken word plays, which the transport gives a speed" do
      # §12.3 gives a speed to the categories that carry spoken word and to nothing else,
      # so a recording of music never draws the one control most likely to run wide.
      book = a_reading!()
      browser = open!("/works/#{book}/play", width: 320, height: 640)

      Browser.click(browser, "#listening-start")
      begun!(browser)

      assert Browser.showing?(browser, "#transport-speed")
      assert_nothing_cut_off(browser)
    end

    test "a release's measurements keep their label on one line beside the tools" do
      # The card is a narrow column beside the tracks at a desktop's width and the page's
      # whole width on a phone, and the tools that measured are named with their versions,
      # which run long; at neither width may the label give its line to them.
      release = a_release!()
      [expression | _rest] = Catalog.expressions_of(release)
      [held | _more] = Catalog.manifestations_of(expression.id)

      tracks =
        Repo.all(
          from track in ManifestationPart,
            join: medium in ManifestationPart,
            on: medium.part_id == track.whole_id,
            where: medium.whole_id == ^held.id,
            select: track.part_id
        )

      assert length(tracks) == 2, "the release holds #{length(tracks)} tracks, not its two"

      # The two tools and versions the household's own analysis records.
      measures = %{
        {"pluteus-native", "1"} => %{"loudness_lufs" => -9.2},
        {"pluteus-sidecar", "1+librosa1.0.0"} => %{"tempo_bpm" => 117.45}
      }

      for track <- tracks, {{tool, version}, body} <- measures do
        {:ok, derivation} =
          Annotations.record_derivation(%{
            tool: tool,
            version: version,
            input_id: track,
            parameters: %{},
            derived_at: DateTime.utc_now()
          })

        {:ok, _} =
          Annotations.annotate(%{
            target_id: track,
            body_type: "measurements",
            body: body,
            derivation_id: derivation.id
          })
      end

      for {width, height} <- [{1440, 900}, {320, 640}] do
        browser = open!("/works/#{release}/play", width: width, height: height)

        Browser.click(browser, "#release-play")
        begun!(browser)
        Browser.await_element(browser, "#release-computed")

        %{"label" => label, "lines" => lines, "tools" => tools} =
          Browser.evaluate(browser, """
          const row = document.querySelector("#release-computed div:last-child");
          const range = document.createRange();
          range.selectNodeContents(row.querySelector("dt"));
          const tops = new Set([...range.getClientRects()].map((r) => Math.round(r.top)));
          return {label: row.querySelector("dt").textContent.trim(), lines: tops.size,
                  tools: row.querySelector("dd").textContent};
          """)

        assert label == "Produced by"
        assert lines == 1, "at #{width}px the label is broken across #{lines} lines"
        assert tools =~ "pluteus-native 1" and tools =~ "pluteus-sidecar 1+librosa1.0.0"

        assert_whole(browser, "#release-computed div:last-child > dd")
        assert_nothing_cut_off(browser)
      end
    end

    test "the top bar gives the principal's name the width its controls leave" do
      # §14.1: the statement is the name, and a few letters and an ellipsis are not one. The
      # words before it stand above it, so the name has the column to itself: 320 less the
      # bar's padding and three 48px controls with their gaps, which is 108.
      browser = open!("/everything", width: 320, height: 640)

      %{"width" => width} = Browser.box(browser, "#top-bar-principal")
      %{"x" => x, "width" => column} = Browser.box(browser, "#top-bar-identity")

      assert width >= 100, "the principal's name has #{width}px at 320"
      assert x >= 0 and x + column <= 320
      assert_whole(browser, "#top-bar-principal")
      assert_nothing_cut_off(browser)
    end

    test "the rail states who the page acts as in full" do
      # §14.1 again, where the rail has room for a line and a principal with no person of
      # its own is said in a sentence longer than one.
      browser = open!("/everything", width: 1440, height: 900)

      assert_whole(browser, "#identity-principal")
    end

    test "and the top bar's menu opens inside the edge, with the way to the notices in it" do
      browser = open!("/everything", width: 320, height: 640)

      Browser.click(browser, "#contexts-top-bar-summary")

      # Drawn, and not merely present: the link is in the document with the menu closed.
      %{"x" => x, "width" => width, "height" => height} = Browser.box(browser, "#top-bar-notices")

      assert width > 0 and height >= 48, "the link is not drawn at a target's size"
      assert x >= 0 and x + width <= 320, "the link runs past the edge, from #{x} for #{width}"
      assert_nothing_cut_off(browser)
    end

    test "and the tab bar's More opens inside the edge, with every mode the four leave out" do
      browser = open!("/everything", width: 320, height: 640)

      Browser.click(browser, "#tab-more-summary")

      for mode <- ~w(recently_added sets) do
        %{"x" => x, "width" => width, "height" => height} = Browser.box(browser, "#tab-#{mode}")

        assert width > 0 and height >= 48, "#{mode} is not drawn at a target's size"
        assert x >= 0 and x + width <= 320, "#{mode} runs past the edge, from #{x} for #{width}"
      end

      assert_nothing_cut_off(browser)
    end

    test "the gateway says every kind, decade and name whole", %{principal: principal} do
      named =
        holding!(
          principal.id,
          "Pride and Prejudice: A Novel in Three Volumes, with the Illustrations of 1894",
          "document"
        )

      _photograph = holding!(principal.id, "A photograph", "photograph")

      for year <- 1900..2020//10 do
        work = holding!(principal.id, "Made in #{year}", "document")
        Pluteus.Actor.as(principal.id, fn -> dated!(work, "#{year}-06-01") end)
      end

      browser = open!("/everything", width: 320, height: 640)

      for kind <- ~w(document photograph) do
        %{"width" => width, "height" => height} = Browser.box(browser, "#kind-#{kind} svg")
        assert width == height, "the #{kind} glyph is squeezed to #{width} by #{height}"
      end

      for year <- 1900..2020//10, do: assert_whole(browser, "#decade-#{year}s > span:nth-child(2)")

      browser = open!("/everything?category=document", width: 320, height: 640)

      assert_whole(browser, "#row-#{named} > span:last-child > span:first-child")
      assert_nothing_cut_off(browser)
    end

    test "and an agent's finder opens inside the edge, with what it offers", %{
      principal: principal
    } do
      book = a_reading!()

      agent =
        Repo.one!(from c in Credit, where: c.work_id == ^book, select: c.agent_id, limit: 1)

      other = holding!(principal.id, "The Left Hand of Darkness", "ebook")

      :ok =
        Pluteus.Actor.as(principal.id, fn ->
          Credits.record({:work, other}, :author, [{"Ursula Le Guin", nil}])
        end)

      browser = open!("/artists/#{agent}", width: 320, height: 640)

      Browser.click(browser, "#agent-same")
      Browser.await_element(browser, "#same-agent-find")
      Browser.type(browser, "#same-agent-find", "Guin")
      Browser.await(browser, ~s|return !!document.querySelector("#same-agent-offers li button")|)

      assert_nothing_cut_off(browser)
    end

    test "and a song's finder opens inside the edge, with what it offers", %{
      principal: principal
    } do
      song = song!(principal.id, "Iron Fist")
      _other = song!(principal.id, "Iron Fist (live at the Hammersmith Odeon, 1981)")

      browser = open!("/works/#{song}", width: 320, height: 640)

      Browser.click(browser, "#song-same")
      Browser.await_element(browser, "#same-track-find")
      Browser.type(browser, "#same-track-find", "Iron")
      Browser.await(browser, ~s|return !!document.querySelector("#same-track-offers li button")|)

      assert_nothing_cut_off(browser)
    end
  end

  # A song held as one file on its own, answered as its work.
  defp song!(principal_id, name) do
    Pluteus.Actor.as(principal_id, fn ->
      {:ok, %{work: work, manifestation: held}} = Catalog.create_work(name)

      {:ok, _} =
        Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)

      {:ok, _} = Catalog.create_digital_item(held.id, name)
      work.id
    end)
  end

  # A holding made at a date, as placement records an issued one.
  defp dated!(work_id, date) do
    [expression | _rest] = Catalog.expressions_of(work_id)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    {:ok, %{res: span}} =
      Catalog.create_named_res(:time_span, %{nomen_string: date, provenance: :automatic})

    {:ok, _} =
      Catalog.associate(manifestation.id, span.id, "time-of-publication-or-manufacture", :automatic)

    :ok
  end

  defp begun!(browser) do
    Browser.await(browser, """
    const m = document.querySelector("#transport-medium");
    return !!m && !m.paused && m.currentTime > 0.3;
    """)
  end

  # Every letter of the element is drawn: nothing overflows its box to be clipped or ended
  # with an ellipsis.
  defp assert_whole(browser, selector) do
    %{"text" => text, "clipped" => clipped} =
      Browser.evaluate(browser, """
      const e = document.querySelector(#{Jason.encode!(selector)});
      return {text: e.textContent.trim(), clipped: e.scrollWidth > e.clientWidth};
      """)

    assert text != "", "#{selector} says nothing"
    refute clipped, "#{selector} is cut short: #{inspect(text)}"
  end

  defp assert_nothing_cut_off(browser) do
    %{"drawn" => drawn, "cut" => cut} = Browser.evaluate(browser, @cut_off)

    assert drawn > 0, "nothing was drawn, so this asserts nothing"
    assert cut == [], "cut off past the 320px edge, where nothing reaches them: #{inspect(cut)}"
  end

  # A reading placed and normalized from the inbox, answered as its work.
  defp a_reading! do
    inbox = IngestFixtures.inbox!()

    IngestFixtures.drop!(
      inbox,
      "#{IngestFixtures.unique_prefix()}/earthsea.m4b",
      IngestFixtures.reading(tags: %{"artist" => "Ursula K. Le Guin"})
    )

    [id] = inbox |> IngestFixtures.acquire_settled!() |> IngestFixtures.acquired()
    IngestFixtures.place_all!(inbox)
    Normalize.normalize_due()

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end
end
