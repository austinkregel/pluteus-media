defmodule PluteusWeb.Live.IdentityTest do
  @moduledoc "The principal a LiveView renders for, on both mounts."

  use PluteusWeb.ConnCase, async: true

  @moduletag capture_log: true

  alias Pluteus.Catalog
  alias Pluteus.Principals

  @subject "ada@example.test"
  @other "grace@example.test"

  setup %{conn: conn} do
    {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

    %{conn: conn |> signed_in_as(@subject) |> on_a_surface(), work: work}
  end

  describe "A rendered entity page can be joined" do
    test "the page carries a forgery token the session can verify", %{conn: conn, work: work} do
      conn = conn |> asking() |> get("/works/#{work.id}")

      assert html_response(conn, 200) =~ "csrf-token"
      assert Plug.Conn.get_session(conn, "_csrf_token")
    end
  end

  describe "spec-10 §14.3. One page, one principal" do
    test "the connected mount establishes the principal from the session", %{
      conn: conn,
      work: work
    } do
      {:ok, _view, html} = conn |> asking() |> get("/works/#{work.id}") |> live()

      assert html =~ "Kind of Blue"
    end

    test "a session that has become another principal's is refused", %{conn: conn, work: work} do
      Principals.admit(issuer(), @other)

      message =
        conn
        |> asking()
        |> on_a_socket_with(held(@other))
        |> get("/works/#{work.id}")
        |> refused()

      assert message =~ "the session is"
      assert message =~ "and the page is"
    end

    test "a socket carrying no session is refused", %{conn: conn, work: work} do
      conn = conn |> asking() |> on_a_socket_with(%{}) |> get("/works/#{work.id}")

      assert refused(conn) =~ "the session carries no principal"
    end

    test "a session that has run out is refused", %{conn: conn, work: work} do
      conn =
        conn
        |> asking()
        |> on_a_socket_with(held(@subject, 0))
        |> get("/works/#{work.id}")

      assert refused(conn) =~ "the session carries no principal"
    end
  end

  defp asking(conn), do: put_req_header(conn, "accept", "text/html")

  defp held(subject, at \\ System.os_time(:second)) do
    %{"signed_in" => %{"issuer" => issuer(), "subject" => subject, "id_token" => "", "at" => at}}
  end

  defp refused(conn) do
    {{%RuntimeError{message: message}, _stacktrace}, _call} = catch_exit(live(conn))

    message
  end
end
