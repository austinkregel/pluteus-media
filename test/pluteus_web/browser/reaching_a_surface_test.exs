defmodule PluteusWeb.Browser.ReachingASurfaceTest do
  @moduledoc """
  A browser reaching a surface.

  Asserted before the obligations it is there to assert, because each of those is a claim
  about a patched live document and none of them means anything if the page never arrived
  or the socket never upgraded.
  """

  use PluteusWeb.BrowserCase

  describe "§4.4, §9.2. A browser reaches a declared surface as the proxy's principal" do
    test "a narrowed surface renders the holding it narrowed to", %{principal: principal} do
      # Narrowed, because the gateway unnarrowed is bands of kinds and counts: a holding's
      # own name is on a row, and rows are what a narrowing leaves.
      holding!(principal.id, "a photograph", "photograph")

      browser = open!("/everything?category=photograph")

      assert Browser.showing?(browser, "#shell")
      assert Browser.document(browser) =~ "a photograph"
    end

    test "the live socket is a websocket, not the long poll it falls back to" do
      # A fallback page patches nothing. The fallback is remembered per tab.
      browser = open!("/everything")

      assert Browser.transport(browser) == "WebSocket"
    end

    test "the viewport is the one asked for, down to the 320px §4.2 holds it complete at" do
      # Chromium does not draw a window narrower than 500px. A narrower request is silently
      # widened to 500px.
      for {width, height} <- [{320, 640}, {390, 844}, {1280, 900}] do
        browser = open!("/everything", width: width, height: height)

        assert Browser.evaluate(browser, "return [window.innerWidth, window.innerHeight]") ==
                 [width, height]

        Browser.close(browser)
      end
    end

    test "a surface not declared is asked for rather than guessed" do
      # A browser that has not declared a surface is asked before anything renders (§4.4).
      # The principal is asserted either way.
      browser = open!("/everything", surface: nil)

      assert Browser.evaluate(browser, "return window.location.pathname") == "/surface"
    end
  end
end
