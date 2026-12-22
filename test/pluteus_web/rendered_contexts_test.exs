defmodule PluteusWeb.RenderedContextsTest do
  @moduledoc "Context modifiers and the resolved value a page renders."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias Pluteus.Principals
  alias PluteusWeb.Contexts
  alias PluteusWeb.Layouts

  defp member(context) do
    {:ok, principal} = Principals.create_principal(%{role: "member"})
    viewer = a_subject()
    {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), viewer)

    Map.merge(context, %{principal: principal, viewer: viewer})
  end

  defp rendered(conn, viewer),
    do: conn |> through_proxy(viewer) |> get("/design") |> html_response(200)

  describe "Annex A.1.6. Which modifiers the store answers for" do
    test "the stored set is the registry's and the controls', never a list of its own" do
      assert Contexts.stored() == ~w(theme contrast motion density)
    end

    test "distance is not stored, because §4.4 records it with the device and A.10.3 makes it follow" do
      refute "distance" in Contexts.stored()
      refute "distance" in Registry.keys()
    end

    test "every context a control offers is one the store admits" do
      for {modifier, contexts} <- Layouts.modifiers(), modifier in Contexts.stored() do
        %{"kind" => "one_of", "values" => admitted} = Registry.domain(modifier)

        assert Enum.sort(contexts) == Enum.sort(admitted),
               "#{modifier}'s controls and its domain disagree"
      end
    end
  end

  describe "Annex A.10.1. The resolved value and the intent" do
    setup ~w(member)a

    test "an outright choice renders both attributes", %{
      conn: conn,
      principal: principal,
      viewer: viewer
    } do
      {:ok, _set} = Preferences.set(principal.id, "theme", "light")

      html = rendered(conn, viewer)

      assert html =~ ~s(data-theme="light")
      assert html =~ ~s(data-theme-intent="light")
    end

    test "a system intent renders the intent and no resolved value", %{
      conn: conn,
      principal: principal,
      viewer: viewer
    } do
      {:ok, _set} = Preferences.set(principal.id, "theme", "system")

      html = rendered(conn, viewer)

      assert html =~ ~s(data-theme-intent="system")
      refute html =~ ~s(data-theme=")
    end

    test "choosing the default context still renders it, or the machine overrules the person",
         %{conn: conn, principal: principal, viewer: viewer} do
      {:ok, _set} = Preferences.set(principal.id, "theme", "dark")

      html = rendered(conn, viewer)

      assert html =~ ~s(data-theme="dark")
      assert html =~ ~s(data-theme-intent="dark")
    end

    test "the stored modifiers are named to the script", %{conn: conn, viewer: viewer} do
      named = Contexts.stored() |> Enum.sort() |> Enum.join(" ")

      assert rendered(conn, viewer) =~ ~s(data-stored="#{named}")
    end

    test "a control states the principal's own choice in the first paint", %{
      conn: conn,
      principal: principal,
      viewer: viewer
    } do
      {:ok, _set} = Preferences.set(principal.id, "density", "compact")

      html = rendered(conn, viewer)

      assert html =~ ~r/data-modifier="density"\s+data-context="compact"\s+aria-pressed="true"/

      assert html =~
               ~r/data-modifier="density"\s+data-context="comfortable"\s+aria-pressed="false"/
    end
  end

  describe "spec-10 §14.5. Not visible to another" do
    setup ~w(member)a

    test "spec-10 §21 one principal's intent does not reach another's render", %{
      conn: conn,
      principal: principal
    } do
      {:ok, _set} = Preferences.set(principal.id, "motion", "reduced")

      other = a_subject()
      html = rendered(conn, other)

      refute html =~ ~s(data-motion="reduced")
      assert html =~ ~s(data-motion-intent="#{Registry.default("motion")}")
    end

    test "what the wire stored is what the page renders", %{conn: conn, viewer: viewer} do
      build_conn()
      |> through_proxy(viewer)
      |> put("/preferences", %{"preferences" => %{"contrast" => "more"}})
      |> json_response(200)

      assert rendered(conn, viewer) =~ ~s(data-contrast="more")
    end
  end

  describe "The script prefers what the server said" do
    test "spec-10 §14.5 a rendered intent outranks this browser's own key", %{conn: conn} do
      html = conn |> get("/design") |> html_response(200)

      {intent_at, _length} = :binary.match(html, "intents[modifier] ||")
      {storage_at, _length} = :binary.match(html, "localStorage.getItem(key(modifier))")

      assert intent_at < storage_at, "this browser's key is consulted before the server's"
    end

    test "a stored modifier does not read this browser's key at all", %{conn: conn} do
      html = conn |> get("/design") |> html_response(200)

      assert html =~ "(stored.has(modifier) ? null : localStorage.getItem(key(modifier)))"
    end

    test "spec-10 §14.5 this browser's key is touched only for a modifier the store does not hold",
         %{conn: conn} do
      html = conn |> get("/design") |> html_response(200)

      {branch_at, _length} = :binary.match(html, "if (stored.has(modifier)) {")
      {persist_at, _length} = :binary.match(html, "persist(modifier, context, previous);")
      {write_at, _length} = :binary.match(html, "localStorage.setItem(key(modifier), context)")
      {clear_at, _length} = :binary.match(html, "localStorage.removeItem(key(modifier))")

      assert branch_at < persist_at
      assert persist_at < write_at, "a stored modifier's press writes this browser's storage"
      assert persist_at < clear_at, "a stored modifier's press clears this browser's storage"
    end
  end
end
