defmodule PluteusWeb.Browser.NoticesTest do
  @moduledoc """
  Reaching the third-party notices keeps what is playing (spec-10 §12.3, Annex A.8.1).

  The player is a sticky child of the chrome, which survives a live navigation and
  nothing else. Whether the notices are one is asserted on the link in
  `PluteusWeb.NoticesLiveTest`; what only a browser shows is the medium itself still
  playing in the same document once they are reached.
  """

  use PluteusWeb.BrowserCase

  setup do
    %{release: a_release!()}
  end

  describe "§12.3. Reaching the notices does not tear down what is playing" do
    test "the same medium plays on, in the same document", %{release: release} do
      browser = playing!(release)

      # A page load starts a new document, which holds neither of these.
      Browser.evaluate(browser, """
      window.__document = "before";
      window.__medium = document.querySelector("#transport-medium");
      window.__from = window.__medium.currentTime;
      return true;
      """)

      Browser.click(browser, "#rail-notices")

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
end
