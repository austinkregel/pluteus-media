defmodule PluteusWeb.Browser.ReachingASurfaceTest do
  @moduledoc "A browser reaching a surface: the page, then the socket upgraded to a WebSocket."

  use PluteusWeb.BrowserCase

  describe "§4.4, §9.2. A browser reaches a declared surface as the principal signed in on it" do
    test "a narrowed surface renders the holding it narrowed to", %{principal: principal} do
      holding!(principal.id, "a photograph", "photograph")

      browser = open!("/everything?category=photograph")

      assert Browser.showing?(browser, "#shell")
      assert Browser.document(browser) =~ "a photograph"
    end

    test "the live socket is a websocket, not the long poll it falls back to" do
      browser = open!("/everything")

      assert Browser.transport(browser) == "WebSocket"
    end

    test "the viewport is the one asked for, down to the 320px §4.2 holds it complete at" do
      for {width, height} <- [{320, 640}, {390, 844}, {1280, 900}] do
        browser = open!("/everything", width: width, height: height)

        assert Browser.evaluate(browser, "return [window.innerWidth, window.innerHeight]") ==
                 [width, height]

        Browser.close(browser)
      end
    end

    test "a surface not declared is asked for rather than guessed" do
      browser = open!("/everything", surface: nil)

      assert Browser.evaluate(browser, "return window.location.pathname") == "/surface"
    end
  end
end
