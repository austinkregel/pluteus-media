defmodule PluteusWeb.Browser.NoticesTest do
  @moduledoc """
  Reaching the third-party notices keeps what is playing (spec-10 §12.3, Annex A.8.1).

  The player is a sticky child of the chrome, which survives a live navigation and
  nothing else. Whether the notices are one is asserted on the link in
  `PluteusWeb.NoticesLiveTest`; what only a browser shows is the medium itself still
  playing in the same document once they are reached.

  Both ways there: the rail's, and below its breakpoint the top bar's menu.
  """

  use PluteusWeb.BrowserCase

  setup do
    %{release: a_release!()}
  end

  describe "§12.3. Reaching the notices does not tear down what is playing" do
    test "from the rail, the same medium plays on in the same document",
         %{release: release} do
      browser = playing!(release)

      plays_on!(browser, fn -> Browser.click(browser, "#rail-notices") end)
    end

    test "from the top bar's menu at 390px, the same", %{release: release} do
      browser = open!("/everything?category=album", width: 390, height: 844)

      Browser.click(browser, "#play-#{release}")

      Browser.await(browser, """
      const m = document.querySelector("#transport-medium");
      return !!m && !m.paused && m.currentTime > 0.3;
      """)

      plays_on!(browser, fn ->
        Browser.click(browser, "#contexts-top-bar-summary")
        Browser.await_element(browser, "#top-bar-notices")
        Browser.click(browser, "#top-bar-notices")
      end)
    end
  end

  defp plays_on!(browser, reach) do
    # A page load starts a new document, which holds neither of these.
    Browser.evaluate(browser, """
    window.__document = "before";
    window.__medium = document.querySelector("#transport-medium");
    window.__from = window.__medium.currentTime;
    return true;
    """)

    reach.()

    Browser.await(browser, """
    return location.pathname === "/notices" && !!document.querySelector("#notices");
    """)

    Process.sleep(1_000)

    %{"document" => document, "same" => same, "paused" => paused, "advanced" => advanced} =
      Browser.evaluate(browser, """
      const m = document.querySelector("#transport-medium");
      return {document: window.__document || null,
              same: m === window.__medium,
              paused: m ? m.paused : null,
              advanced: m ? m.currentTime - window.__from : null};
      """)

    assert document == "before", "reaching the notices loaded a new document"
    assert same, "the medium was replaced on the way to the notices"
    assert paused == false, "the medium stopped on the way to the notices"
    assert advanced > 0.5, "playback advanced #{inspect(advanced)}s after the notices opened"
  end
end
