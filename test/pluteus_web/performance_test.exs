defmodule PluteusWeb.PerformanceTest do
  @moduledoc "What the performance recorder keeps of the work it hears about."

  use PluteusWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Principals
  alias Pluteus.Repo
  alias PluteusWeb.Performance

  setup do
    :ok = Performance.reset()
  end

  defp request(route, work, params \\ %{}) do
    about = %{conn: build_conn(), route: route, path_params: params, log: false}
    :telemetry.span([:phoenix, :router_dispatch], about, fn -> {work.(), about} end)
  end

  defp job(worker, work) do
    about = %{job: %{worker: worker}}
    :telemetry.span([:oban, :job], about, fn -> {work.(), about} end)
  end

  defp cost(key) do
    with %{cost: cost} <- Enum.find(Performance.works(), &(&1.key == key)), do: cost
  end

  defp statement(sql), do: Enum.find(Performance.statements(), &(&1.sql == sql))

  defp an_administrator! do
    subject = a_subject()
    {:ok, admin} = Principals.create_principal(%{role: "administrator", username: "ada"})
    {:ok, _bound} = Principals.bind_identity(admin.id, issuer(), subject)
    build_conn() |> signed_in_as(subject) |> on_a_surface()
  end

  test "a request is counted with its queries, their rows and the ones it repeats" do
    request("/counted", fn ->
      for each <- [1, 1, 2], do: Repo.query!("select $1::int as counted", [each])
    end)

    key = {:request, "GET /counted"}

    assert %{runs: 1, failed: 0, queries: 3, rows: 3, repeated: 1} = cost(key)
    assert %{runs: 3, rows: 3, most_rows: 1, id: id} = statement("select $1::int as counted")
    assert [%{statement: ^id, runs: 3, repeated: 1}] = Performance.asked_by(key)
    assert [%{work: ^key, step: :request}] = Performance.asking(id)
  end

  test "database time is apart by running, decoding and waiting, and they make the whole" do
    request("/apart", fn -> Repo.query!("select pg_sleep(0.02)") end)

    assert %{split: split, database: database} = cost({:request, "GET /apart"})
    assert split.running >= 20_000
    assert split.running + split.decoding + split.waiting == database
  end

  test "the slowest run is kept whichever order they come in" do
    for milliseconds <- [1, 30, 2],
        do: request("/slowest", fn -> Process.sleep(milliseconds) end)

    assert %{runs: 3, slowest: slowest, typical: typical} = cost({:request, "GET /slowest"})
    assert slowest >= 30_000
    assert typical < slowest
  end

  test "the slowest run keeps its queries in the order they ran, with repeats marked" do
    request("/run", fn -> Repo.query!("select 1 as quick") end)

    request("/run", fn ->
      Repo.query!("select 1 as first, pg_sleep(0.01)")
      Repo.query!("select 1 as second, pg_sleep(0.01)")
      Repo.query!("select 1 as first, pg_sleep(0.01)")
    end)

    assert %{slowest_run: run} = Performance.work({:request, "GET /run"})
    first = statement("select 1 as first, pg_sleep(0.01)")
    second = statement("select 1 as second, pg_sleep(0.01)")

    refute first == nil or second == nil
    assert run.queries == 3
    assert Enum.map(run.longest, & &1.repeat?) |> Enum.count(& &1) <= 1
    assert Enum.map(run.longest, & &1.offset) == Enum.sort(Enum.map(run.longest, & &1.offset))
    assert run.took >= Enum.sum_by(run.longest, & &1.took)
  end

  test "a run's queries past the longest are counted and not kept" do
    request("/many", fn -> for each <- 1..90, do: Repo.query!("select #{each} as many") end)

    assert %{slowest_run: %{queries: 90, longest: longest}} =
             Performance.work({:request, "GET /many"})

    assert Enum.count(longest) == 12
  end

  test "how long runs took is kept by quarter doublings" do
    for _each <- 1..3, do: request("/spread", fn -> Process.sleep(5) end)

    assert %{spread: spread, typical: typical} = cost({:request, "GET /spread"})
    assert spread |> Map.values() |> Enum.sum() == 3
    assert typical >= 5_000

    for took <- [1, 999, 5_000, 17_600_000] do
      {from, until} = took |> Performance.slot() |> Performance.bounds()
      assert from <= took + 1 and took < until
    end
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

  test "a request that raises is counted as failed, with when" do
    before = System.os_time(:millisecond)
    assert_raise RuntimeError, fn -> request("/raising", fn -> raise "raised" end) end

    assert %{runs: 1, failed: 1, failed_at: failed_at} = cost({:request, "GET /raising"})
    assert failed_at in before..System.os_time(:millisecond)
  end

  test "no value a query is given is kept" do
    request("/private", fn -> Repo.query!("select $1::text", ["a private search"]) end)
    key = {:request, "GET /private"}

    kept =
      {Performance.works(), Performance.work(key), Performance.statements(),
       Performance.asked_by(key), Performance.timeline()}

    refute inspect(kept, limit: :infinity, printable_limit: :infinity) =~ "a private search"
  end

  test "a query outside any request, page or job is background work" do
    Repo.query!("select 1 as unattended")

    assert %{runs: nil, typical: nil, queries: 1} = cost({:background, "Background"})
  end

  test "a query a page runs on a message is counted under that page" do
    Task.async(fn ->
      Process.delete(:"$callers")
      Process.put(:"$process_label", {Phoenix.LiveView, PluteusWeb.FindingsLive, "lv:1"})
      Repo.query!("select 1 as messaged")
    end)
    |> Task.await()

    assert %{steps: [%{step: :message, cost: %{queries: 1}}]} =
             Performance.work({:page, "FindingsLive"})
  end

  test "a query run in a task is counted under what started the task" do
    request("/tasked", fn ->
      Task.await(Task.async(fn -> Repo.query!("select 1 as tasked") end))
    end)

    assert %{queries: 1} = cost({:request, "GET /tasked"})
    assert cost({:background, "Background"}) == nil
  end

  test "a page's mount and the address read after it are one run of one page" do
    conn = an_administrator!()
    :ok = Performance.reset()

    {:ok, _live, _html} = live(conn, ~p"/everything")

    assert %{cost: %{runs: runs}, steps: steps} = Performance.work({:page, "/everything"})
    by_step = Map.new(steps, &{&1.step, &1.cost.runs})

    assert %{request: 1, mount: 1} = by_step
    refute Map.has_key?(by_step, :patch)
    assert runs == 2
  end

  test "a music app's request is named by its endpoint, and an unknown one by the route" do
    request("/rest/:endpoint", fn -> :ok end, %{"endpoint" => "ping.view"})
    request("/rest/:endpoint", fn -> :ok end, %{"endpoint" => "made-up"})

    assert cost({:app, "ping"})
    assert cost({:app, "/rest/:endpoint"})
    refute cost({:app, "made-up"})
  end

  test "database time is kept by the five minutes it fell in and what asked for it" do
    job("Pluteus.Workers.PlaceAcquisitions", fn -> Repo.query!("select pg_sleep(0.01)") end)
    request("/rest/:endpoint", fn -> Repo.query!("select 1") end, %{"endpoint" => "ping"})

    kinds = Performance.timeline() |> Map.values() |> Enum.reduce(&Map.merge/2)

    assert kinds.job >= 10_000
    assert is_map_key(kinds, :app)

    for began <- Map.keys(Performance.timeline()),
        do: assert(rem(began, Performance.bucket_seconds()) == 0)
  end

  test "a library scan is kept from when it began to when it ended" do
    job("Pluteus.Workers.AdoptFromLibrary", fn ->
      assert [{_began, nil}] = Performance.scans()
      Process.sleep(2)
    end)

    assert [{began, ended}] = Performance.scans()
    assert ended > began

    job("Pluteus.Workers.PlaceAcquisitions", fn -> :ok end)
    assert Performance.scans() == [{began, ended}]
  end

  test "what is older than the days kept is dropped" do
    request("/aged", fn -> Repo.query!("select 1") end)
    job("Pluteus.Workers.AdoptSighted", fn -> :ok end)
    now = System.os_time(:second)

    :ok = Performance.tidy(now)
    refute Performance.timeline() == %{}
    refute Performance.scans() == []

    :ok = Performance.tidy(now + (Performance.days_kept() + 1) * 86_400)
    assert Performance.timeline() == %{}
    assert Performance.scans() == []
  end

  test "past its capacity it keeps what it has and counts what it turns away" do
    for each <- 1..1_001, do: request("/each/#{each}", fn -> :ok end)

    assert Enum.count(Performance.works()) == 1_000
    assert Performance.about().turned_away >= 1
  end

  test "a reset forgets everything" do
    request("/forgotten", fn -> Repo.query!("select 1 as forgotten") end)
    :ok = Performance.reset()

    refute cost({:request, "GET /forgotten"})
    refute statement("select 1 as forgotten")
    assert Performance.timeline() == %{}
    assert Performance.about().recording?
  end
end
