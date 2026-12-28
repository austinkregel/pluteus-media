defmodule PluteusWeb.DashboardTest do
  @moduledoc "The developer dashboard: who reaches it, and its Pages and Queries."

  use PluteusWeb.ConnCase, async: false

  alias Pluteus.Principals
  alias Pluteus.Repo
  alias PluteusWeb.Dashboard.Figures
  alias PluteusWeb.Performance

  @route "/a/recorded/route"
  @sql "select 1 as recorded"

  setup do
    subject = a_subject()
    {:ok, admin} = Principals.create_principal(%{role: "administrator", username: "ada"})
    {:ok, _bound} = Principals.bind_identity(admin.id, issuer(), subject)

    :ok = Performance.reset()
    about = %{conn: build_conn(), route: @route, path_params: %{}, log: false}

    :telemetry.span([:phoenix, :router_dispatch], about, fn ->
      {Repo.query!(@sql), about}
    end)

    recorded = Enum.find(Performance.statements(), &(&1.sql == @sql))

    %{conn: build_conn() |> signed_in_as(subject) |> on_a_surface(), recorded: recorded}
  end

  test "a member is refused" do
    conn = build_conn() |> signed_in_as(a_subject("bo")) |> on_a_surface()

    assert conn |> get("/dashboard/pages") |> response(403)
  end

  test "someone signed out does not reach it" do
    conn = get(build_conn(), "/dashboard/pages")

    assert conn.status in [302, 401, 403]
    refute conn.resp_body =~ "performance-pages"
  end

  test "Settings links to it", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings")

    assert has_element?(live, "#settings-dashboard[href='/dashboard/pages']")
  end

  test "Pages lists each kind of work, and one opens on its queries", %{conn: conn} do
    {:ok, live, _html} = live(conn, "/dashboard/pages")
    assert has_element?(live, "#performance-pages", @route)

    work = Figures.to_param({:request, "GET #{@route}"})
    {:ok, live, _html} = live(conn, "/dashboard/pages?" <> URI.encode_query(work: work))
    assert has_element?(live, "#performance-page-queries", @sql)
  end

  test "Pages sorts by every column it offers and finds by name", %{conn: conn} do
    for by <- ~w(kind name runs failed typical slowest queries repeated database rows) do
      {:ok, live, _html} = live(conn, "/dashboard/pages?sort_by=#{by}&sort_dir=desc")
      assert has_element?(live, "#performance-pages", @route)
    end

    {:ok, live, _html} = live(conn, "/dashboard/pages?search=nothing-like-it")
    refute has_element?(live, "#performance-pages", @route)
  end

  test "Queries lists each query, and one opens on what asks for it",
       %{conn: conn, recorded: recorded} do
    {:ok, live, _html} = live(conn, "/dashboard/queries?search=recorded")
    assert has_element?(live, "#performance-queries", @sql)

    {:ok, live, _html} = live(conn, "/dashboard/queries?statement=#{recorded.id}")
    assert has_element?(live, "#performance-statement", @sql)
    assert has_element?(live, "#performance-query-pages", @route)
  end

  test "Opening a row goes to it, across both pages", %{conn: conn, recorded: recorded} do
    {:ok, live, _html} = live(conn, "/dashboard/pages?search=recorded")
    live |> element("#performance-pages tr[phx-click=open]") |> render_click()
    assert has_element?(live, "#performance-page-queries", @sql)

    live
    |> element("#performance-page-queries tr[phx-value-statement='#{recorded.id}']")
    |> render_click()

    {path, _flash} = assert_redirect(live)
    assert path =~ "/dashboard/queries"
    assert path =~ recorded.id
  end

  test "a link to what is not recorded says so", %{conn: conn} do
    {:ok, live, _html} = live(conn, "/dashboard/pages?work=request:gone")
    assert has_element?(live, "#performance-unrecorded", "Not recorded")

    {:ok, live, _html} = live(conn, "/dashboard/queries?statement=gone")
    assert has_element?(live, "#performance-unrecorded", "Not recorded")
  end

  test "Reset forgets what was recorded", %{conn: conn} do
    {:ok, live, _html} = live(conn, "/dashboard/pages")
    live |> element("#performance-reset") |> render_click()

    refute Enum.any?(Performance.works(), &(&1.key == {:request, "GET #{@route}"}))
  end
end
