defmodule PluteusWeb.PageControllerTest do
  use PluteusWeb.ConnCase

  alias Pluteus.Design.Tokens

  test "GET /design renders the design language", %{conn: conn} do
    html = conn |> get(~p"/design") |> html_response(200)

    assert html =~ "The design language"
  end

  test "GET /design shows every sys colour role", %{conn: conn} do
    # The page reads the roles from the token file, so a role added there appears without
    # a template edit. A.11 makes the `sys` names the public interface.
    html = conn |> get(~p"/design") |> html_response(200)

    roles =
      Tokens.all()
      |> Map.keys()
      |> Enum.filter(&String.starts_with?(&1, "sys.color."))

    for role <- roles do
      variable = role |> String.replace_prefix("sys.", "sys-") |> String.replace(".", "-")

      assert html =~ "var(--#{variable})", "#{role} is not rendered anywhere"
    end
  end

  test "GET /design offers every context, and the two attributes each records", %{conn: conn} do
    # A.10.1 requires the resolved value and the person's intent to be recorded. The
    # script writes them. This asserts that each of the five modifiers has its controls.
    html = conn |> get(~p"/design") |> html_response(200)

    for {modifier, contexts} <- PluteusWeb.Layouts.modifiers() do
      assert html =~ ~s(data-modifier="#{modifier}")

      for context <- contexts do
        assert html =~ ~s(data-context="#{context}")
      end
    end

    assert html =~ ~s|root.setAttribute(`data-${modifier}`, resolve(modifier, intent));|
    assert html =~ ~s|root.setAttribute(`data-${modifier}-intent`, intent);|
  end

  test "GET /design links to the notices",
       %{conn: conn} do
    assert conn |> get(~p"/design") |> html_response(200) =~ ~s(href="/notices")
  end

  test "GET /design carries no daisyUI class and no framework marketing", %{conn: conn} do
    # daisyUI is removed (A.10.1). A class left behind renders as nothing, with no error.
    html = conn |> get(~p"/design") |> html_response(200)

    for class <- ~w(btn-primary alert-info card badge base-content base-200 toast) do
      refute html =~ ~s(class="#{class}), "a daisyUI class survives: #{class}"
      refute html =~ " #{class} ", "a daisyUI class survives: #{class}"
    end

    refute html =~ "Peace of mind from prototype to production"
    refute html =~ "phoenixframework.org"
  end
end
