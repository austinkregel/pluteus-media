defmodule PluteusWeb.Browser.RailTest do
  @moduledoc "The rail at the sizes the board draws, collapsing to its glyphs and back."

  use PluteusWeb.BrowserCase

  describe "The rail at the board's sizes" do
    test "a row stands 36px, the identity 52px and the rail 240px wide, at every density" do
      browser = open!("/everything")

      for density <- ~w(comfortable compact) do
        Browser.evaluate(browser, "document.documentElement.dataset.density = arguments[0]", [
          density
        ])

        assert Browser.box(browser, "#mode-everything")["height"] == 36, density
      end

      assert Browser.box(browser, "#rail")["width"] == 240
      assert Browser.box(browser, "#mode-everything")["height"] == 36
      assert Browser.box(browser, "#rail-findings")["height"] == 36
      assert Browser.box(browser, "#rail-search")["height"] == 36
      assert Browser.box(browser, "#identity-rail-summary")["height"] == 52
    end

    test "the identity's menu opens whole above the identity, the width of the rail" do
      browser = open!("/everything", width: 1280, height: 720)

      Browser.click(browser, "#identity-rail-summary")
      Browser.await_element(browser, "#rail-theme-dark")

      %{"menu" => menu, "summary" => summary, "rail" => rail} =
        Browser.evaluate(browser, """
        const box = (e) => { const r = e.getBoundingClientRect(); return {top: r.top, bottom: r.bottom, left: r.left, right: r.right}; };
        const panel = document.querySelector("#rail-theme").closest("div.absolute");
        return {menu: box(panel), summary: box(document.querySelector("#identity-rail-summary")),
                rail: box(document.querySelector("#rail"))};
        """)

      assert menu["top"] >= 0
      assert menu["bottom"] <= summary["top"]
      assert menu["left"] == rail["left"] + 12
      assert menu["right"] == rail["right"] - 13
    end
  end

  describe "§17.5. The identity's menu closes on Escape" do
    test "Escape closes the open menu and returns focus to the identity" do
      browser = open!("/everything")

      Browser.click(browser, "#identity-rail-summary")
      Browser.await(browser, "return document.querySelector('#identity-rail').open")
      Browser.focus(browser, "#rail-account")

      Browser.evaluate(browser, """
      document.activeElement.dispatchEvent(new KeyboardEvent("keydown", {key: "Escape", bubbles: true}));
      """)

      refute Browser.evaluate(browser, "return document.querySelector('#identity-rail').open")
      assert {"summary", "identity-rail-summary"} = Browser.focused(browser)
    end
  end

  describe "The rail collapses to its glyphs and back" do
    test "a press collapses it, the choice holds across surfaces and a reload, and a press restores it" do
      browser = open!("/everything")
      Browser.evaluate(browser, "localStorage.removeItem('pluteus:rail')")

      Browser.click(browser, "#rail-collapse")

      Browser.await(
        browser,
        "return document.querySelector('#rail').getBoundingClientRect().width === 64"
      )

      assert {"button", "rail-expand"} = Browser.focused(browser)
      home = Browser.box(browser, "#mode-everything")
      assert home["width"] == 48
      assert home["height"] == 48

      Browser.click(browser, "#mode-people")

      Browser.await(
        browser,
        "return location.pathname === '/people' && window.liveSocket.main.isConnected()"
      )

      assert Browser.box(browser, "#rail")["width"] == 64

      Browser.go(browser, Proxy.url("/everything"))

      assert Browser.box(browser, "#rail")["width"] == 64

      Browser.click(browser, "#rail-expand")

      Browser.await(
        browser,
        "return document.querySelector('#rail').getBoundingClientRect().width === 240"
      )

      assert {"button", "rail-collapse"} = Browser.focused(browser)
    end
  end
end
