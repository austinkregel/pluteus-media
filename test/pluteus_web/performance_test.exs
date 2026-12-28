defmodule PluteusWeb.PerformanceTest do
  @moduledoc "What the performance recorder keeps of the work it hears about."

  use PluteusWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Repo
  alias PluteusWeb.Performance

  setup do
    :ok = Performance.reset()
  end

  defp request(route, work, params \\ %{}) do
    about = %{conn: build_conn(), route: route, path_params: params, log: false}
    :telemetry.span([:phoenix, :router_dispatch], about, fn -> {work.(), about} end)
  end

  defp work(key), do: Enum.find(Performance.works(), &(&1.key == key))

  defp statement(sql), do: Enum.find(Performance.statements(), &(&1.sql == sql))

  test "a request is counted with its queries, their rows and the ones it repeats" do
    request("/counted", fn ->
      for each <- [1, 1, 2], do: Repo.query!("select $1::int as counted", [each])
    end)

    assert %{runs: 1, failed: 0, queries: 3, rows: 3, repeated: 1} =
             work({:request, "GET /counted"})

    assert %{runs: 3, rows: 3, most_rows: 1, id: id} = statement("select $1::int as counted")

    assert [%{statement: ^id, runs: 3, repeated: 1}] =
             Performance.asked_by({:request, "GET /counted"})

    assert [%{key: {:request, "GET /counted"}}] = Performance.asking(id)
  end

  test "the slowest run is kept whichever order they come in" do
    for milliseconds <- [1, 30, 2],
        do: request("/slowest", fn -> Process.sleep(milliseconds) end)

    assert %{runs: 3, slowest: slowest, typical: typical} = work({:request, "GET /slowest"})
    assert slowest >= 30_000
    assert typical < slowest
  end

  test "a query is placed at the line that runs it" do
    query = from(p in "principals", select: p.username, where: p.username == "placed")
    line = __ENV__.line + 1
    Repo.query!("select 1 as placed")
    Repo.all(query)

    assert statement("select 1 as placed").at == "test/pluteus_web/performance_test.exs:#{line}"

    built = Enum.find(Performance.statements(), &(&1.sql =~ "= 'placed'"))
    assert built.at == "test/pluteus_web/performance_test.exs:#{line + 1}"
  end

  test "a query that fails is counted as failed" do
    request("/failing", fn -> Repo.query("select no_such_column") end)

    assert %{runs: 1, failed: 1} = statement("select no_such_column")
  end

  test "a request that raises is counted as failed" do
    assert_raise RuntimeError, fn -> request("/raising", fn -> raise "raised" end) end

    assert %{runs: 1, failed: 1} = work({:request, "GET /raising"})
  end

  test "no value a query is given is kept" do
    request("/private", fn -> Repo.query!("select $1::text", ["a private search"]) end)

    kept =
      {Performance.works(), Performance.statements(),
       Performance.asked_by({:request, "GET /private"})}

    refute inspect(kept, limit: :infinity, printable_limit: :infinity) =~ "a private search"
  end

  test "a query outside any request, page or job is background work" do
    Repo.query!("select 1 as unattended")

    assert %{runs: nil, typical: nil, queries: 1} = work({:other, "Background"})
  end

  test "a query a page runs on a message is counted under that page" do
    Task.async(fn ->
      Process.put(:"$process_label", {Phoenix.LiveView, PluteusWeb.FindingsLive, "lv:1"})
      Repo.query!("select 1 as messaged")
    end)
    |> Task.await()

    assert %{queries: 1} = work({:page, "FindingsLive message"})
  end

  test "a music app's request is named by its endpoint, and an unknown one by the route" do
    request("/rest/:endpoint", fn -> :ok end, %{"endpoint" => "ping.view"})
    request("/rest/:endpoint", fn -> :ok end, %{"endpoint" => "made-up"})

    assert work({:request, "GET /rest/ping"})
    assert work({:request, "GET /rest/:endpoint"})
    refute work({:request, "GET /rest/made-up"})
  end

  test "past its capacity it keeps what it has and counts what it turns away" do
    for each <- 1..501, do: request("/each/#{each}", fn -> :ok end)

    assert Enum.count(Performance.works()) == 500
    assert Performance.about().turned_away >= 1
  end

  test "a reset forgets everything" do
    request("/forgotten", fn -> Repo.query!("select 1 as forgotten") end)
    :ok = Performance.reset()

    refute work({:request, "GET /forgotten"})
    refute statement("select 1 as forgotten")
    assert Performance.about().recording?
  end
end
