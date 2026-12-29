defmodule PluteusWeb.PerformanceLiveTest do
  @moduledoc "The performance pages: who reaches them, and what they show of what was recorded."

  use PluteusWeb.ConnCase, async: false

  alias Pluteus.Principals
  alias Pluteus.Repo
  alias PluteusWeb.Performance
  alias PluteusWeb.Performance.Figures

  @route "/a/recorded/route"
  @key {:request, "GET #{@route}"}
  @sql "select 1 as recorded, pg_sleep(0.05)"

  setup do
    subject = a_subject()
    {:ok, admin} = Principals.create_principal(%{role: "administrator", username: "ada"})
    {:ok, _bound} = Principals.bind_identity(admin.id, issuer(), subject)

    :ok = Performance.reset()
    recorded = record(fn -> for _each <- 1..2, do: Repo.query!(@sql) end)

    %{conn: build_conn() |> signed_in_as(subject) |> on_a_surface(), recorded: recorded}
  end

  defp record(work) do
    about = %{conn: build_conn(), route: @route, path_params: %{}, log: false}
    :telemetry.span([:phoenix, :router_dispatch], about, fn -> {work.(), about} end)
    Enum.find(Performance.statements(), &(&1.sql == @sql))
  end

  defp work_at(key, more \\ []),
    do: ~p"/settings/performance/work?#{[{:of, Figures.to_param(key)} | more]}"

  test "a member is refused" do
    conn = build_conn() |> signed_in_as(a_subject("bo")) |> on_a_surface()

    for path <- [~p"/settings/performance", work_at(@key), ~p"/settings/performance/query/any"],
        do: assert(conn |> get(path) |> response(403))
  end

  test "someone signed out does not reach it" do
    conn = get(build_conn(), ~p"/settings/performance")

    assert conn.status in [302, 401, 403]
    refute conn.resp_body =~ "performance-title"
  end

  test "Settings links to it", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings")

    assert {:ok, _performance, _html} =
             live
             |> element("#settings-performance-link")
             |> render_click()
             |> follow_redirect(conn, ~p"/settings/performance")
  end

  test "the overview leads with what was slowest, repeated and failed", %{conn: conn} do
    assert_raise RuntimeError, fn -> record(fn -> raise "raised" end) end
    {:ok, live, _html} = live(conn, ~p"/settings/performance")

    assert has_element?(live, "#performance-slowest-query", "Limit")
    assert has_element?(live, "#performance-repeats", "GET #{@route}")
    assert has_element?(live, "#performance-failed", "GET #{@route}")
    assert has_element?(live, "#performance-timeline-bars [title]")
  end

  test "A.2.7 the timeline states in words what its bars show by colour", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")

    for id <- ["performance-timeline", "performance-timeline-narrow"] do
      assert has_element?(live, "[aria-hidden=true] > * > ##{id}-bars")
      assert has_element?(live, "##{id}-figures-list li", "Pages and requests")
    end
  end

  test "a search's count is announced, and nothing is where none was made", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")
    refute has_element?(live, "#shell-announcement", ~r/\S/)

    live |> element("#performance-find") |> render_change(%{find: @route})
    assert has_element?(live, "#shell-announcement", "1 page or job")

    live |> element("#performance-find") |> render_change(%{find: "zzyzx"})
    assert has_element?(live, "#shell-announcement", "No page or job named")
  end

  test "a narrow row does not state twice the figure it is ordered by", %{conn: conn} do
    row = "#performance-works-narrow li"

    {:ok, live, _html} = live(conn, ~p"/settings/performance?find=recorded&by=slowest")
    assert has_element?(live, row, " typical")
    refute has_element?(live, row, " slowest")

    {:ok, live, _html} = live(conn, ~p"/settings/performance?find=recorded&by=typical")
    assert has_element?(live, row, " slowest")
    refute has_element?(live, row, " typical")
  end

  test "Pages and jobs opens one kind of work on its queries", %{conn: conn, recorded: recorded} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance?find=recorded")

    live |> element("#performance-works-table a", "GET #{@route}") |> render_click()
    assert_patch(live, work_at(@key))

    assert has_element?(live, "#performance-title", "GET #{@route}")
    assert has_element?(live, "#performance-slowest-queries", "Repeat")
    assert has_element?(live, "#performance-typical-parts")

    live |> element("#performance-asked-#{recorded.id}") |> render_click()
    assert_patch(live, ~p"/settings/performance/query/#{recorded.id}")
    assert has_element?(live, "#performance-sql-lines", "recorded")
  end

  test "a page has its steps, and a request that is none has not", %{conn: conn} do
    {:ok, _live, _html} = live(conn, ~p"/settings")

    {:ok, live, _html} = live(conn, work_at({:page, "/settings"}))
    assert has_element?(live, "#performance-title", "Settings")
    assert has_element?(live, "#performance-steps-table", "Mount")

    {:ok, live, _html} = live(conn, work_at(@key))
    refute has_element?(live, "#performance-steps")
  end

  test "one query has its plan, its text and what runs it", %{conn: conn, recorded: recorded} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance/query/#{recorded.id}")

    assert has_element?(live, "#performance-plan-steps", "Result")
    assert has_element?(live, "#performance-sql-text", @sql)
    assert has_element?(live, "#performance-asked-for-table", "GET #{@route}")
    refute has_element?(live, "#performance-sql-whole")
  end

  test "a long query's text opens in full", %{conn: conn} do
    long = "select 1 as long where " <> Enum.map_join(1..20, " and ", &"#{&1} = #{&1}")
    Repo.query!(long)
    %{id: id} = Enum.find(Performance.statements(), &(&1.sql == long))

    {:ok, live, _html} = live(conn, ~p"/settings/performance/query/#{id}")
    refute has_element?(live, "#performance-sql-lines", "20 = 20")

    live |> element("#performance-sql-whole") |> render_click()
    assert has_element?(live, "#performance-sql-lines", "20 = 20")
  end

  test "each list is ordered by every column it offers", %{conn: conn} do
    for {show, columns} <- [
          works: ~w(name typical slowest queries database),
          queries: ~w(at runs average slowest rows database)
        ],
        by <- columns,
        way <- ~w(asc desc) do
      path = ~p"/settings/performance?#{[show: show, by: by, way: way, find: "recorded"]}"
      {:ok, live, _html} = live(conn, path)

      sorted = if way == "asc", do: "ascending", else: "descending"
      assert has_element?(live, "#performance-#{show} th[aria-sort=#{sorted}]")
    end

    for by <- ~w(at per_run repeated average slowest rows database) do
      {:ok, live, _html} = live(conn, work_at(@key, by: by))
      assert has_element?(live, "#performance-asked th[aria-sort]")
    end
  end

  test "a heading turns the order it is already in", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")

    live |> element("#performance-works-table-by-database") |> render_click()
    assert has_element?(live, "#performance-works th[aria-sort=ascending]", "Database time")
  end

  test "the narrow list is ordered by its own control", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")

    live |> element("#performance-works-order") |> render_change(%{by: "slowest"})
    assert has_element?(live, "#performance-works th[aria-sort=descending]", "Slowest")
  end

  test "a search finds a page by name and a query by its text or its file", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")

    live |> element("#performance-find") |> render_change(%{find: "RECORDED/route"})
    assert has_element?(live, "#performance-works-table", @route)

    live |> element("#performance-find") |> render_change(%{find: "zzyzx"})
    assert has_element?(live, "#performance-none", "zzyzx")

    for find <- ["as recorded", "performance_live_test.exs"] do
      {:ok, live, _html} = live(conn, ~p"/settings/performance?#{[show: "queries", find: find]}")
      assert has_element?(live, "#performance-queries-table", "performance_live_test.exs")
    end
  end

  test "a long list shows more when asked", %{conn: conn} do
    for each <- 1..20, do: Repo.query!("select #{each} as lengthy")
    {:ok, live, _html} = live(conn, ~p"/settings/performance?show=queries&find=lengthy")

    assert has_element?(live, "#performance-queries-list-shown", "12 of 20")
    live |> element("#performance-queries-list-more") |> render_click()
    assert has_element?(live, "#performance-queries-list-shown", "20 of 20")
    refute has_element?(live, "#performance-queries-list-more")
  end

  test "a link to what is not recorded says so", %{conn: conn} do
    {:ok, live, _html} = live(conn, work_at({:request, "GET /gone"}))
    assert has_element?(live, "#performance-unrecorded", "Not recorded")

    {:ok, live, _html} = live(conn, ~p"/settings/performance/query/gone")
    assert has_element?(live, "#performance-unrecorded", "Not recorded")
  end

  test "an order, a count or a kind of work there is none of is a bad request", %{conn: conn} do
    for path <- [
          ~p"/settings/performance?by=password",
          ~p"/settings/performance?way=sideways",
          ~p"/settings/performance?shown=-1",
          ~p"/settings/performance?show=secrets",
          ~p"/settings/performance/work",
          ~p"/settings/performance/work?of=nonsense"
        ],
        do: assert_error_sent(400, fn -> get(conn, path) end)
  end

  test "Clear figures forgets what was recorded", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings/performance")
    live |> element("#performance-clear") |> render_click()

    refute Enum.any?(Performance.works(), &(&1.key == @key))
  end

  test "what there was no room for is counted", %{conn: conn} do
    for each <- 1..1_001,
        do:
          :telemetry.span(
            [:phoenix, :router_dispatch],
            %{conn: build_conn(), route: "/each/#{each}", path_params: %{}, log: false},
            fn -> {:ok, %{}} end
          )

    {:ok, live, _html} = live(conn, ~p"/settings/performance")
    assert has_element?(live, "#performance-full", "not kept")
  end
end
