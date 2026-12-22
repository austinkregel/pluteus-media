defmodule PluteusWeb.Browser.FacetsTest do
  @moduledoc "Facet groups as a browser presses them."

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
