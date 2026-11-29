defmodule PluteusWeb.Browser.FacetsTest do
  @moduledoc """
  [spec-10] §9.3's facet groups, pressed in a real browser.

  A facet value reaches the server as a parameter of the press, and a button sends its own
  `value` attribute under the name `value` whatever else it carries, so a value sent under
  that name arrives empty. A test of rendered markup sends the parameters it is handed and
  cannot see this; only a browser sends what the button carries.
  """

  use PluteusWeb.BrowserCase

  describe "§9.3. A facet value is a toggle" do
    test "pressing one adds it to the address, and pressing it again takes it off",
         %{principal: principal} do
      holding!(principal.id, "a letter", "document")
      holding!(principal.id, "a scan", "scan")

      browser = open!("/everything?category=document")

      Browser.click(browser, "#facet-category-scan")
      Browser.await(browser, "return window.location.search === '?category=document%2Cscan'")

      Browser.click(browser, "#facet-category-document")
      Browser.await(browser, "return window.location.search === '?category=scan'")

      assert Browser.showing?(browser, ~s|#facet-category-scan[aria-pressed="true"]|)
    end
  end
end
