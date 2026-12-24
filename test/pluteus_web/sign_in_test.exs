defmodule PluteusWeb.SignInTest do
  @moduledoc "Signing in and out through a provider, from the browser's side."

  use PluteusWeb.ConnCase, async: false

  @moduletag capture_log: true

  alias Pluteus.Administration
  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registrar
  alias Pluteus.OidcProviderFake
  alias Pluteus.Principals
  alias PluteusWeb.Endpoint
  alias PluteusWeb.Session

  setup do
    provider = OidcProviderFake.start!()
    configured = Application.fetch_env!(:pluteus, Oidc)
    on_exit(fn -> Application.put_env(:pluteus, Oidc, configured) end)

    Application.put_env(
      :pluteus,
      Oidc,
      Keyword.merge(configured,
        issuer: provider.issuer,
        client: {:registered, OidcProviderFake.initial_access_token()},
        key: :crypto.strong_rand_bytes(32)
      )
    )

    %{provider: provider}
  end

  describe "with the provider reached" do
    setup do
      :ok = Registrar.establish!(Oidc.config(), Endpoint.url())
      start_supervised!(Oidc.worker(Oidc.config(), Oidc.Provider))
      :ok
    end

    test "a browser comes back to the page it asked for, signed in", %{conn: conn} do
      asked = conn |> browser() |> get("/design?at=type")
      assert redirected_to(asked) == "/auth/sign-in?return_to=%2Fdesign%3Fat%3Dtype"

      back = asked |> recycle() |> get(redirected_to(asked)) |> returned()
      assert redirected_to(back) == "/design?at=type"

      page = back |> recycle() |> get("/design")
      assert html_response(page, 200)
      assert page.assigns.principal.id == Principals.principal_for(issuer(), "1").id
    end

    test "a first arrival is a Member named after its email", %{conn: conn} do
      conn |> sign_in() |> returned()

      assert %{role: "member", username: "ada"} = Principals.principal_for(issuer(), "1")
    end

    test "the same person arriving again is the same principal", %{conn: conn, provider: provider} do
      conn |> sign_in() |> returned()
      first = Principals.principal_for(issuer(), "1")

      OidcProviderFake.change(provider, :person, %{"sub" => "1", "email" => "new@household.test"})
      again = build_conn() |> sign_in() |> returned()

      page = again |> recycle() |> get("/design")
      assert page.assigns.principal.id == first.id
      assert page.assigns.principal.username == "ada"
    end

    test "a page elsewhere is not returned to", %{conn: conn} do
      for elsewhere <- ["https://evil.test/", "//evil.test/", "///evil.test/"] do
        back = conn |> get("/auth/sign-in", %{"return_to" => elsewhere}) |> returned()

        assert "/" <> rest = redirected_to(back)
        refute String.starts_with?(rest, "/")
      end
    end

    test "an answer no sign-in in this browser asked for is refused", %{conn: conn} do
      away = sign_in(conn)
      %{"code" => code, "state" => state} = authorized(away)

      stranger = get(build_conn(), "/auth/callback", %{"code" => code, "state" => state})

      assert html_response(stranger, 400) =~ "Sign-in expired"
      refute get_session(stranger, "signed_in")
    end

    test "an answer is taken once", %{conn: conn} do
      away = sign_in(conn)
      answer = authorized(away)

      back = away |> recycle() |> get("/auth/callback", answer)
      assert redirected_to(back) == "/"

      again = back |> recycle() |> get("/auth/callback", answer)
      assert html_response(again, 400) =~ "Sign-in expired"
    end

    test "two sign-ins begun in one browser both finish", %{conn: conn} do
      first = conn |> get("/auth/sign-in", %{"return_to" => "/design"})
      second = first |> recycle() |> get("/auth/sign-in", %{"return_to" => "/account"})

      back = second |> recycle() |> get("/auth/callback", authorized(first))
      assert redirected_to(back) == "/design"

      also = back |> recycle() |> get("/auth/callback", authorized(second))
      assert redirected_to(also) == "/account"
    end

    test "the provider's refusal is shown as it was given", %{conn: conn} do
      away = sign_in(conn)

      refused =
        away
        |> recycle()
        |> get("/auth/callback", %{
          "state" => state(away),
          "error" => "access_denied",
          "error_description" => "Not in this team"
        })

      assert html_response(refused, 403) =~ "access_denied: Not in this team"
    end

    test "a token that does not hold signs nobody in", %{conn: conn, provider: provider} do
      OidcProviderFake.change(provider, :claims, %{"aud" => "another"})

      back = conn |> sign_in() |> returned()

      assert html_response(back, 502) =~ "Not signed in"
      refute get_session(back, "signed_in")
      assert Principals.principal_for(issuer(), "1") == nil
    end

    test "a retired principal is refused while the provider still admits it", %{conn: conn} do
      conn |> sign_in() |> returned()
      retire(Principals.principal_for(issuer(), "1"))

      back = build_conn() |> sign_in() |> returned()

      assert html_response(back, 403) =~ "Removed from this household"
      refute get_session(back, "signed_in")
    end

    test "signing out ends the session here, disconnects its sockets and goes to the provider's",
         %{conn: conn, provider: provider} do
      back = conn |> sign_in() |> returned()
      live = back |> get_session() |> Session.live_socket_id()
      Endpoint.subscribe(live)

      out = back |> recycle() |> post("/auth/sign-out")

      url = URI.parse(redirected_to(out))
      asked = URI.decode_query(url.query)
      assert "#{url.scheme}://#{url.host}:#{url.port}" == provider.issuer
      assert asked["post_logout_redirect_uri"] == Endpoint.url() <> "/auth/signed-out"
      assert asked["id_token_hint"] == back |> get_session() |> Session.id_token()

      assert_receive %Phoenix.Socket.Broadcast{topic: ^live, event: "disconnect"}
      assert out |> recycle() |> get("/design") |> response(401)
    end
  end

  describe "with the provider not reached" do
    setup %{provider: provider} do
      :ok = Registrar.establish!(Oidc.config(), Endpoint.url())
      config = %{Oidc.config() | issuer: "http://127.0.0.1:1"}
      start_supervised!(Oidc.worker(config, Oidc.Provider))
      %{provider: provider}
    end

    test "signing in says so", %{conn: conn} do
      assert conn |> sign_in() |> html_response(503) =~ "Provider not reached yet"
    end

    test "signing out still ends the session here, and says what is left", %{conn: conn} do
      out = conn |> signed_in_as("1") |> post("/auth/sign-out")

      assert html_response(out, 503) =~ "Still signed in at 127.0.0.1"
      assert out |> recycle() |> get("/design") |> response(401)
    end
  end

  test "signing out with no session shows the signed-out page", %{conn: conn} do
    out = post(conn, "/auth/sign-out")

    assert redirected_to(out) == "/auth/signed-out"
    assert out |> recycle() |> get("/auth/signed-out") |> html_response(200) =~ "Signed out"
  end

  defp browser(conn), do: put_req_header(conn, "accept", "text/html")

  defp sign_in(conn), do: get(conn, "/auth/sign-in")

  defp returned(away), do: away |> recycle() |> get("/auth/callback", authorized(away))

  defp authorized(away) do
    {:ok, {{_version, 302, _reason}, headers, _body}} =
      :httpc.request(
        :get,
        {String.to_charlist(redirected_to(away)), []},
        [autoredirect: false],
        []
      )

    back = headers |> List.keyfind(~c"location", 0) |> elem(1) |> to_string() |> URI.parse()
    URI.decode_query(back.query)
  end

  defp state(away) do
    away
    |> redirected_to()
    |> URI.parse()
    |> Map.fetch!(:query)
    |> URI.decode_query()
    |> Map.fetch!("state")
  end

  defp retire(principal) do
    {:ok, admin} = Principals.create_principal(%{role: "administrator"})
    {:ok, _retired} = Administration.retire_principal(admin, principal.id)
  end
end
