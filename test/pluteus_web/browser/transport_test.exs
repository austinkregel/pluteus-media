defmodule PluteusWeb.Browser.TransportTest do
  @moduledoc """
  The transport as a browser plays through it ([spec-10] §12.3).

  What is asserted here is what the hook draws as the element plays and what reaches the
  element from the page beside it, neither of which a rendered page carries: the server
  renders the bar once and the client moves it.
  """

  use PluteusWeb.BrowserCase

  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.IngestFixtures

  describe "§12.3. The position is said in words as it plays" do
    test "the slider's value is a length heard, not a clock's figures" do
      book = a_reading!()
      browser = open!("/works/#{book}/play")

      Browser.click(browser, "#listening-start")
      begun!(browser)

      said =
        Browser.evaluate(browser, """
        return document.querySelector("#transport-position").getAttribute("aria-valuetext");
        """)

      assert said =~ ~r/^\d+ seconds? of \d+ seconds?$/, "the slider says #{inspect(said)}"
    end
  end

  describe "§12.3. A control states the action it will perform" do
    test "a reading playing is paused from its own page" do
      book = a_reading!()
      browser = open!("/works/#{book}/play")

      Browser.click(browser, "#listening-start")
      begun!(browser)

      Browser.await(
        browser,
        ~s|return document.querySelector("#listening-start").getAttribute("aria-label") === "Pause"|
      )

      Browser.click(browser, "#listening-start")

      Browser.await(browser, ~s|return document.querySelector("#transport-medium").paused|)

      Browser.await(
        browser,
        ~s|return document.querySelector("#listening-start").getAttribute("phx-click") === "play-entry"|
      )
    end
  end

  describe "§12.3. Volume is on the transport" do
    test "the level beside the slider follows it" do
      book = a_reading!()
      browser = open!("/works/#{book}/play")

      Browser.click(browser, "#listening-start")
      begun!(browser)

      Browser.evaluate(browser, """
      const volume = document.querySelector("#transport-volume");
      volume.value = "55";
      volume.dispatchEvent(new Event("input", {bubbles: true}));
      return true;
      """)

      assert Browser.evaluate(browser, """
             return document.querySelector("#transport-volume-level").textContent.trim();
             """) == "55%"

      assert Browser.evaluate(browser, """
             return document.querySelector("#transport-volume").getAttribute("aria-valuetext");
             """) == "55 per cent"
    end
  end

  defp begun!(browser) do
    Browser.await(browser, """
    const m = document.querySelector("#transport-medium");
    return !!m && !m.paused && m.currentTime > 0.3;
    """)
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
