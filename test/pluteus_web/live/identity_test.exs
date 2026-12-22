defmodule PluteusWeb.Live.IdentityTest do
  @moduledoc "The principal a LiveView renders for, on both mounts."

  use PluteusWeb.ConnCase, async: true

  @moduletag capture_log: true

  alias Pluteus.Catalog

  @subject "ada@example.test"
  @other "grace@example.test"

  setup %{conn: conn} do
    {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

    %{conn: conn |> through_proxy(@subject) |> on_a_surface(), work: work}
  end

  describe "A rendered entity page can be joined" do
    test "the page carries a forgery token the session can verify", %{conn: conn, work: work} do
      conn = conn |> asking() |> get("/works/#{work.id}")

      assert html_response(conn, 200) =~ "csrf-token"
      assert Plug.Conn.get_session(conn, "_csrf_token")
    end
  end

  describe "spec-10 §14.3. One page, one principal" do
    test "the connected mount establishes the principal from the socket", %{
      conn: conn,
      work: work
    } do
      {:ok, _view, html} = conn |> asking() |> get("/works/#{work.id}") |> live()

      assert html =~ "Kind of Blue"
    end

    test "a socket naming another principal is refused", %{conn: conn, work: work} do
      message =
        conn |> asking() |> on_a_socket_as(@other) |> get("/works/#{work.id}") |> refused()

      assert message =~ "the socket is"
      assert message =~ "and the page is"
    end

    test "a socket carrying no principal is refused", %{conn: conn, work: work} do
      conn =
        conn
        |> asking()
        |> Plug.Conn.put_private(:live_view_connect_info, Phoenix.ConnTest.build_conn())
        |> get("/works/#{work.id}")

      assert refused(conn) =~ "the socket carries no principal"
    end

    test "the dead render stands on the session alone", %{conn: conn, work: work} do
      assert conn |> asking() |> get("/works/#{work.id}") |> html_response(200) =~ "Kind of Blue"
    end
  end

  defp asking(conn), do: put_req_header(conn, "accept", "text/html")

  defp refused(conn) do
    {{%RuntimeError{message: message}, _stacktrace}, _call} = catch_exit(live(conn))

    message
  end
end
