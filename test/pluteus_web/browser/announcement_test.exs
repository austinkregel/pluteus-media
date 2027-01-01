defmodule PluteusWeb.Browser.AnnouncementTest do
  @moduledoc "A live region exists before it speaks, and an unchanged message does not re-announce."

  use PluteusWeb.BrowserCase

  alias Pluteus.Ingest

  @kind "text_is_not_utf8"
  @one_chosen ~s|return document.querySelector("#kind-set_aside").textContent.trim() === "Set aside 1"|

  setup do
    %{findings: for(_each <- 1..2, do: recorded!())}
  end

  describe "42. A live region is rendered before it speaks" do
    test "it is present and empty before anything has been said" do
      browser = open!("/findings")

      assert Browser.showing?(browser, "#shell-announcement")

      assert Browser.evaluate(browser, """
             return document.querySelector("#shell-announcement").textContent.trim();
             """) == ""
    end
  end

  describe "42. An unchanged message produces no re-announcement" do
    test "spec-10 §17.7 the first message reaches the region and the second does not touch it",
         %{findings: [one, two]} do
      browser = open!("/findings/kinds/#{@kind}")
      watch(browser)

      set_aside_all_but!(browser, two)
      Browser.await(browser, ~s|return window.__mutations.length > 0|)
      Browser.await(browser, ~s|return !document.querySelector("#finding-#{one.id}")|)

      assert said(browser) == "1 set aside"

      forget(browser)

      Browser.click(browser, "#choose-#{two.id}")
      Browser.await(browser, @one_chosen)
      Browser.click(browser, "#kind-set_aside")
      Browser.await(browser, ~s|return !document.querySelector("#finding-#{two.id}")|)

      assert said(browser) == "1 set aside"

      assert mutations(browser) == [],
             "the region was touched although what it says did not change: " <>
               inspect(mutations(browser))
    end
  end

  defp set_aside_all_but!(browser, kept) do
    Browser.click(browser, "#choose-#{kept.id}")
    Browser.await(browser, @one_chosen)
    Browser.click(browser, "#kind-set_aside")
  end

  defp watch(browser) do
    Browser.evaluate(browser, """
    window.__mutations = [];
    const region = document.querySelector("#shell-announcement");
    window.__observer = new MutationObserver((records) => {
      records.forEach((r) => window.__mutations.push(r.type));
    });
    window.__observer.observe(region, {childList: true, characterData: true, subtree: true,
                                       attributes: true});
    return true;
    """)
  end

  defp forget(browser) do
    Browser.evaluate(browser, "window.__mutations = []; return true;")
  end

  defp mutations(browser), do: Browser.evaluate(browser, "return window.__mutations")

  defp said(browser) do
    Browser.evaluate(browser, """
    return document.querySelector("#shell-announcement").textContent.trim();
    """)
  end

  defp recorded! do
    Ingest.record_finding(%{
      stage: :normalize,
      kind: @kind,
      permanent: false,
      detail: %{},
      location: "a6/89/#{Ecto.UUID.generate()}",
      recorded_at: DateTime.utc_now()
    })
  end
end
