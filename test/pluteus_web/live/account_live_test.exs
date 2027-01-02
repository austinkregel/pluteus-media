defmodule PluteusWeb.AccountLiveTest do
  @moduledoc "The account page: app passwords and username."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals

  setup %{conn: conn} do
    subject = a_subject()

    %{
      conn: conn |> signed_in_as(subject) |> on_a_surface(),
      ada: Principals.admit(issuer(), subject)
    }
  end

  describe "spec-07 §3.2 An app password made here signs an app in" do
    test "by the address and username shown beside it", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")

      live
      |> form("#app-password-form", app: %{name: " Feishin on the laptop "})
      |> render_submit()

      password = shown(live)

      assert live |> element("#app-password-created") |> render() =~ "Feishin on the laptop"
      assert live |> element("#created-connection") |> render() =~ ada.username
      assert live |> element("#created-connection") |> render() =~ "http://" <> conn.host

      signed_in =
        build_conn()
        |> get("/rest/ping", %{"u" => ada.username, "p" => password, "f" => "json"})
        |> json_response(200)

      assert signed_in["subsonic-response"]["status"] == "ok"
      assert [%{device: %{label: "Feishin on the laptop"}}] = Principals.app_passwords_of(ada.id)
    end

    test "and is on the page only until the panel is closed", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/account")
      live |> form("#app-password-form", app: %{name: "Feishin"}) |> render_submit()
      password = shown(live)

      live |> element("#app-password-done") |> render_click()

      refute render(live) =~ password
      assert has_element?(live, "#app-passwords li", "Feishin")

      {:ok, _again, html} = live(conn, ~p"/account")
      refute html =~ password
      assert html =~ "Feishin"
    end

    test "and needs a name", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")

      assert live |> form("#app-password-form", app: %{name: "  "}) |> render_submit() =~
               "Needs a name"

      assert Principals.app_passwords_of(ada.id) == []
    end
  end

  describe "spec-07 §3.4 What an app password grants is chosen here, and shown" do
    test "everything, where nothing is unchecked", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")
      live |> form("#app-password-form", app: %{name: "Feishin"}) |> render_submit()

      assert [%{granted: granted}] = Principals.app_passwords_of(ada.id)
      assert granted == [:read_catalog, :stream, :own_consumption]
    end

    test "only what is checked, which its row says", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")

      live
      |> form("#app-password-form",
        app: %{name: "Hub", stream: "false", own_consumption: "false"}
      )
      |> render_submit()

      assert [%{granted: [:read_catalog], device_id: id}] = Principals.app_passwords_of(ada.id)

      allowed = live |> element("#app-password-allows-#{id}") |> render()
      assert allowed =~ "Read the library"
      refute allowed =~ "Play and download"
      refute allowed =~ "Plays, stars and playlists"
    end

    test "and something has to be", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")

      refute has_element?(live, "#app-allows[aria-describedby]")
      assert has_element?(live, "#app-allows-refused[role=status]")

      refused = submit_with_nothing_allowed(live, "Hub")

      assert refused =~ ~s(value="Hub")
      assert has_element?(live, "#app-allows[aria-describedby=app-allows-refused]")
      assert has_element?(live, "#app-allows-refused", "Needs at least one")
      assert Principals.app_passwords_of(ada.id) == []
    end

    test "which is said beside a missing name", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")

      assert submit_with_nothing_allowed(live, "") =~ "Needs a name"
      assert has_element?(live, "#app-allows-refused", "Needs at least one")
      assert Principals.app_passwords_of(ada.id) == []
    end

    defp submit_with_nothing_allowed(live, name) do
      live
      |> form("#app-password-form",
        app: %{name: name, read_catalog: "false", stream: "false", own_consumption: "false"}
      )
      |> render_submit()
    end
  end

  describe "spec-07 §3.2 An app password is revoked here" do
    test "once the person has said so twice", %{conn: conn, ada: ada} do
      %{device: device, password: password} = PrincipalFixtures.an_app_password(ada.id, "Phone")
      {:ok, live, _html} = live(conn, ~p"/account")

      live |> element("#ask-revoke-#{device.id}") |> render_click()
      live |> element("#keep-#{device.id}") |> render_click()
      assert {:ok, _signed_in} = Principals.for_app_password(password)

      live |> element("#ask-revoke-#{device.id}") |> render_click()
      live |> element("#revoke-#{device.id}") |> render_click()

      assert {:error, :invalid} = Principals.for_app_password(password)
      refute has_element?(live, "#app-password-#{device.id}")
    end

    test "and one just made stops being shown", %{conn: conn, ada: ada} do
      {:ok, live, _html} = live(conn, ~p"/account")
      live |> form("#app-password-form", app: %{name: "Phone"}) |> render_submit()
      [%{device_id: id}] = Principals.app_passwords_of(ada.id)

      live |> element("#ask-revoke-#{id}") |> render_click()
      live |> element("#revoke-#{id}") |> render_click()

      refute has_element?(live, "#app-password-created")
    end
  end

  describe "spec-07 §3.2 Only the principal's own are here" do
    test "and neither its browsers nor another's app passwords are listed", context do
      other = Principals.admit(issuer(), a_subject("grace"))
      PrincipalFixtures.an_app_password(other.id, "Grace's phone")

      {:ok, live, html} = live(context.conn, ~p"/account")

      refute html =~ "Grace&#39;s phone"
      refute has_element?(live, "#app-passwords")
    end

    test "and another's is not revoked by naming it", %{conn: conn} do
      other = Principals.admit(issuer(), a_subject("grace"))
      %{device: device, password: password} = PrincipalFixtures.an_app_password(other.id, "Phone")
      {:ok, live, _html} = live(conn, ~p"/account")

      Process.flag(:trap_exit, true)
      catch_exit(render_click(live, "revoke", %{"device" => device.id}))

      assert {:ok, _signed_in} = Principals.for_app_password(password)
    end
  end

  describe "spec-07 §3.2 A username is changed here" do
    test "to one that is free", %{conn: conn, ada: ada} do
      name = "ada-l-#{System.unique_integer([:positive])}"
      {:ok, live, _html} = live(conn, ~p"/account")

      live |> form("#username-form", principal: %{username: name}) |> render_submit()

      assert Principals.get_principal(ada.id).username == name
      assert live |> element("#connection") |> render() =~ name
    end

    test "and not to one somebody has", %{conn: conn, ada: ada} do
      other = Principals.admit(issuer(), a_subject("grace"))
      {:ok, live, _html} = live(conn, ~p"/account")

      assert live
             |> form("#username-form", principal: %{username: other.username})
             |> render_submit() =~ "is already taken"

      assert Principals.get_principal(ada.id).username == ada.username
    end
  end

  describe "spec-07 §3.2 It is reached from every surface" do
    test "by the rail and the top bar's menu, keeping what is playing", %{conn: conn} do
      for link <- ["#rail-account", "#top-bar-account"] do
        {:ok, live, _html} = live(conn, ~p"/everything")

        assert {:error, {:live_redirect, %{to: "/account"}}} =
                 live |> element(link) |> render_click()
      end
    end

    test "and says which page it is", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/account")

      assert has_element?(live, "#rail-account[aria-current=page]")
      assert has_element?(live, "#transport-live")
    end

    test "by a principal and nobody else" do
      assert get(build_conn(), ~p"/account").status == 401
    end
  end

  defp shown(live) do
    [_all, password] =
      Regex.run(~r/value="([^"]+)"/, live |> element("#app-password") |> render())

    password
  end
end
