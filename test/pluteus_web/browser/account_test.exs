defmodule PluteusWeb.Browser.AccountTest do
  @moduledoc "Making an app password in a browser: what is copied and where focus goes."

  use PluteusWeb.BrowserCase

  alias Pluteus.PrincipalFixtures

  @enter ""

  test "spec-07 §3.2 the app password is copied whole, and the page says so" do
    browser = open!("/account")
    Browser.await_element(browser, "[data-phx-main].phx-connected")

    Browser.type(browser, "#app-name", "Feishin" <> @enter)
    Browser.await_element(browser, "#app-password-created")

    Browser.evaluate(browser, """
    document.addEventListener("copy", () => { window.__copied = String(document.getSelection()) ||
      document.activeElement.value });
    if (navigator.clipboard)
      navigator.clipboard.writeText = async (text) => { window.__copied = text };
    return true;
    """)

    Browser.click(browser, "#app-password-copy")

    Browser.await(browser, """
    return document.querySelector("#app-password-copied").textContent.trim() === "Copied";
    """)

    assert Browser.evaluate(browser, """
           return window.__copied === document.querySelector("#app-password").value;
           """)
  end

  test "spec-10 §17.7 the focus goes to the app password, and closed, to an empty name for the next" do
    browser = open!("/account")
    Browser.await_element(browser, "[data-phx-main].phx-connected")

    Browser.type(browser, "#app-name", "Feishin" <> @enter)
    Browser.await(browser, "return document.activeElement.id === 'app-password'")
    refute Browser.showing?(browser, "#app-password-form")

    await_live_view_focusing_twice(browser)
    Browser.press(browser, "#app-password-done")

    Browser.await(browser, """
    const field = document.activeElement;
    return field.id === "app-name" && field.value === "";
    """)
  end

  test "spec-10 §17.7 asked whether to revoke, the answer takes the focus", %{
    principal: principal
  } do
    %{device: device} = PrincipalFixtures.an_app_password(principal.id, "Phone")

    browser = open!("/account")
    Browser.await_element(browser, "[data-phx-main].phx-connected")

    Browser.press(browser, "#ask-revoke-#{device.id}")
    Browser.await_element(browser, "#revoke-#{device.id}")
    Browser.await(browser, "return document.activeElement.id === 'revoke-#{device.id}'")
  end

  test "every control is identified, and nothing is wider than a phone" do
    browser = open!("/account", width: 390, height: 844)
    Browser.await_element(browser, "[data-phx-main].phx-connected")
    Browser.type(browser, "#app-name", "Feishin" <> @enter)
    Browser.await_element(browser, "#app-password-created")

    assert unidentified(browser) == []

    assert Browser.evaluate(browser, """
           const page = document.documentElement;
           return page.scrollWidth <= page.clientWidth;
           """)
  end

  defp await_live_view_focusing_twice(browser) do
    true =
      Browser.evaluate(browser, """
      return new Promise((done) =>
        requestAnimationFrame(() => requestAnimationFrame(() => done(true))));
      """)
  end
end
