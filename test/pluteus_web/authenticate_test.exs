defmodule PluteusWeb.AuthenticateTest do
  @moduledoc "Which requests a session admits, over every route there is."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Administration
  alias Pluteus.Principals

  @open [
    "/auth/sign-in",
    "/auth/callback",
    "/auth/sign-out",
    "/auth/signed-out",
    "/rest/:endpoint"
  ]

  describe "without a session" do
    test "every route is refused but signing in, signing out and the app-password surface", %{
      conn: conn
    } do
      guarded = Enum.reject(PluteusWeb.Router.__routes__(), &(&1.path in @open))
      assert Enum.any?(guarded, &(&1.path == "/devices"))

      for %{verb: verb, path: path} <- guarded do
        method = if verb == :*, do: :get, else: verb
        answered = conn |> dispatch(PluteusWeb.Endpoint, method, addressed(path), %{})

        assert {method, path, answered.status} == {method, path, 401}
      end
    end

    test "a browser is sent to sign in and a client is told", %{conn: conn} do
      page = conn |> put_req_header("accept", "text/html") |> get("/everything?category=album")

      assert redirected_to(page) ==
               "/auth/sign-in?return_to=%2Feverything%3Fcategory%3Dalbum"

      answered = conn |> put_req_header("accept", "application/json") |> get("/devices")
      assert %{"title" => "unauthenticated"} = Jason.decode!(answered.resp_body)
      assert answered.status == 401
    end

    test "a browser's write is refused rather than sent to sign in", %{conn: conn} do
      answered = conn |> put_req_header("accept", "text/html") |> post("/surface", %{})

      assert answered.status == 401
    end

    test "headers a proxy would assert an identity in are not read", %{conn: conn} do
      answered =
        conn
        |> put_req_header("x-authentik-email", a_subject())
        |> put_req_header("x-forwarded-user", a_subject())
        |> get("/devices")

      assert answered.status == 401
    end
  end

  describe "with a session" do
    test "its principal is attached", %{conn: conn} do
      subject = a_subject()
      page = conn |> signed_in_as(subject) |> get("/design")

      assert page.status == 200
      assert page.assigns.principal.id == Principals.principal_for(issuer(), subject).id
    end

    test "the bare address goes to Home", %{conn: conn} do
      assert conn |> signed_in_as(a_subject()) |> get("/") |> redirected_to() == "/everything"
    end

    test "it ends when its time is up", %{conn: conn} do
      subject = a_subject()
      Principals.admit(issuer(), subject)
      lasts = Pluteus.Oidc.session_seconds()
      now = System.os_time(:second)

      assert conn
             |> with_session(session(subject, now - lasts + 60))
             |> get("/devices")
             |> response(200)

      assert conn
             |> with_session(session(subject, now - lasts))
             |> get("/devices")
             |> response(401)
    end

    test "one altered or sealed under another secret is no session", %{conn: conn} do
      cookie = session(a_subject())

      for forged <- [cookie <> "a", String.reverse(cookie), "guessed"] do
        assert conn |> with_session(forged) |> get("/devices") |> response(401)
      end
    end

    test "one from another issuer is no session", %{conn: conn} do
      subject = a_subject()
      Principals.admit("https://elsewhere.test", subject)

      cookie = PluteusWeb.Session.minted(%{arrival(subject) | issuer: "https://elsewhere.test"})

      assert conn |> with_session(cookie) |> get("/devices") |> response(401)
    end

    test "a principal retired during it is refused with that reason", %{conn: conn} do
      subject = a_subject()
      conn = signed_in_as(conn, subject)
      assert conn |> get("/devices") |> response(200)

      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      member = Principals.principal_for(issuer(), subject)
      {:ok, _retired} = Administration.retire_principal(admin, member.id)

      refused = get(conn, "/devices")
      assert refused.status == 403
      assert Jason.decode!(refused.resp_body)["title"] == "retired"
    end

    test "its cookie is encrypted, and kept from scripts and other sites", %{conn: conn} do
      subject = a_subject()

      page =
        conn |> signed_in_as(subject) |> put_req_header("accept", "text/html") |> get("/design")

      options = page.resp_cookies[PluteusWeb.Session.cookie()]

      assert options.same_site == "Lax"
      refute options[:http_only] == false
      refute decoded(options.value) =~ subject
    end
  end

  describe "a write under a session" do
    test "needs the token its pages carry", %{conn: conn} do
      conn = conn |> signed_in_as(a_subject()) |> guarded_against_forgery()

      assert_error_sent 403, fn ->
        put(conn, "/preferences", %{"preferences" => %{"theme" => "light"}})
      end

      page = conn |> put_req_header("accept", "text/html") |> get("/design")
      [_all, token] = Regex.run(~r/name="csrf-token" content="([^"]+)"/, html_response(page, 200))

      written =
        page
        |> recycle()
        |> guarded_against_forgery()
        |> put_req_header("x-csrf-token", token)
        |> put("/preferences", %{"preferences" => %{"theme" => "light"}})

      assert response(written, 200)
    end
  end

  defp with_session(conn, cookie),
    do: Plug.Test.put_req_cookie(conn, PluteusWeb.Session.cookie(), cookie)

  defp guarded_against_forgery(conn),
    do: Plug.Conn.put_private(conn, :plug_skip_csrf_protection, false)

  defp addressed(path) do
    path
    |> String.split("/")
    |> Enum.map_join("/", fn
      ":" <> _name -> Ecto.UUID.generate()
      segment -> segment
    end)
  end

  defp decoded(cookie) do
    cookie
    |> String.split(".")
    |> Enum.map_join(fn part ->
      case Base.url_decode64(part, padding: false) do
        {:ok, bytes} -> bytes
        :error -> part
      end
    end)
  end
end
