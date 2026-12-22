defmodule PluteusWeb.IdentifyTest do
  @moduledoc "Principal resolution for rendered and refused requests."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Administration
  alias Pluteus.Principals

  describe "a request the proxy did not forward" do
    test "renders, with no principal and nothing said about contexts", %{conn: conn} do
      conn = get(conn, "/design")

      assert conn.status == 200
      assert is_nil(conn.assigns.principal)

      refute html_response(conn, 200) =~ "data-stored"
    end
  end

  describe "a secret that is present and wrong is never an absent one" do
    test "a guessed secret is refused rather than rendered", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-pluteus-proxy-secret", "guessed")
        |> put_req_header("x-authentik-email", a_subject())
        |> get("/design")

      assert conn.status == 401
    end

    test "the proxy's own secret naming nobody is refused", %{conn: conn} do
      conn = conn |> via_proxy() |> get("/design")

      assert conn.status == 401
    end
  end

  describe "a request the proxy forwarded" do
    test "the principal is attached", %{conn: conn} do
      conn = conn |> through_proxy(a_subject()) |> get("/design")

      assert conn.status == 200
      assert conn.assigns.principal.role == "member"
    end

    test "a retired principal is refused with the status its reason carries", %{conn: conn} do
      {:ok, principal} = Principals.create_principal(%{role: "member"})
      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      viewer = a_subject()

      {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), viewer)
      {:ok, _retired} = Administration.retire_principal(admin, principal.id)

      conn = conn |> through_proxy(viewer) |> get("/design")

      assert conn.status == 403
      assert Jason.decode!(conn.resp_body)["title"] == "retired"
    end
  end
end
