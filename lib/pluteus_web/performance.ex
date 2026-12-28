defmodule PluteusWeb.Performance do
  @moduledoc "What each page, request, music app call and job costs, and the queries behind it, held in memory since the app started."

  use GenServer

  alias PluteusWeb.SubsonicController

  @steps __MODULE__.Steps
  @durations __MODULE__.Durations
  @statements __MODULE__.Statements
  @askings __MODULE__.Askings
  @slowest __MODULE__.Slowest
  @timeline __MODULE__.Timeline
  @scans __MODULE__.Scans
  @running __MODULE__.Running
  @about __MODULE__.About
  @figures [@steps, @durations, @statements, @askings, @slowest, @timeline]
  @tables @figures ++ [@scans, @running, @about]

  @capacity %{@steps => 1_000, @statements => 2_000, @askings => 10_000}
  @arity %{@steps => 13, @statements => 12, @askings => 7}
  @distinct_in_one_run 5_000
  @kept_while_running 64
  @kept_of_the_slowest_run 12

  @bucket_seconds 300
  @days_kept 7
  @tidied_every_ms 300_000

  @handler "performance"
  @frame :pluteus_performance_frame
  @mounted :pluteus_performance_mounted
  @page :pluteus_performance_page

  @repos [Pluteus.Repo, Pluteus.Jobs.Repo, Pluteus.Corpus.Repo]
  @queries [
    [:pluteus, :repo, :query],
    [:pluteus, :jobs, :repo, :query],
    [:pluteus, :corpus, :repo, :query]
  ]

  @spans [
    [:phoenix, :router_dispatch],
    [:phoenix, :live_view, :mount],
    [:phoenix, :live_view, :handle_params],
    [:phoenix, :live_view, :handle_event],
    [:phoenix, :live_view, :render],
    [:phoenix, :live_component, :handle_event],
    [:oban, :job]
  ]

  @scanning ~w(AdoptFromLibrary AdoptSighted)

  @typedoc "What a kind of work is: a page, a request that is none, a music app's call, a job, or neither."
  @type kind :: :page | :request | :app | :job | :background

  @typedoc "A kind of work, by what it is and its name."
  @type work_key :: {kind(), String.t()}

  @typedoc "One part of a page's work, or the whole of a request or a job."
  @type step ::
          :request | :mount | :patch | :render | :message | :job | :other | {:event, String.t()}

  @typedoc "Times in microseconds, apart by what they went on."
  @type split :: %{
          running: non_neg_integer(),
          decoding: non_neg_integer(),
          waiting: non_neg_integer()
        }

  @typedoc "How many runs took how long, by quarter doubling of a microsecond."
  @type spread :: %{non_neg_integer() => pos_integer()}

  @typedoc "What a kind of work, or one step of it, has cost, in microseconds. Runs and times are nil where only its queries are seen."
  @type cost :: %{
          runs: pos_integer() | nil,
          failed: non_neg_integer(),
          failed_at: integer() | nil,
          typical: non_neg_integer() | nil,
          slowest: non_neg_integer() | nil,
          slowest_at: integer() | nil,
          total: non_neg_integer(),
          queries: non_neg_integer(),
          run_queries: non_neg_integer(),
          database: non_neg_integer(),
          split: split(),
          rows: non_neg_integer(),
          repeated: non_neg_integer(),
          repeated_time: non_neg_integer(),
          spread: spread()
        }

  @typedoc "One run, with its longest queries in the order they ran."
  @type run :: %{
          step: step(),
          began_at: integer(),
          took: non_neg_integer(),
          queries: non_neg_integer(),
          database: non_neg_integer(),
          longest: [
            %{
              statement: String.t(),
              offset: non_neg_integer(),
              took: non_neg_integer(),
              repeat?: boolean()
            }
          ]
        }

  @typedoc "What one query has cost, in microseconds, from the line that runs it."
  @type statement :: %{
          id: String.t(),
          repo: module(),
          sql: String.t(),
          at: String.t() | nil,
          runs: non_neg_integer(),
          failed: non_neg_integer(),
          total: non_neg_integer(),
          split: split(),
          slowest: non_neg_integer(),
          rows: non_neg_integer(),
          most_rows: non_neg_integer()
        }

  @typedoc "What one query has cost within one step of one kind of work."
  @type asking :: %{
          work: work_key(),
          step: step(),
          statement: String.t(),
          runs: non_neg_integer(),
          total: non_neg_integer(),
          slowest: non_neg_integer(),
          rows: non_neg_integer(),
          repeated: non_neg_integer(),
          repeated_time: non_neg_integer()
        }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl GenServer
  def init(nil) do
    for table <- @tables do
      :ets.new(table, [:named_table, :public, :set, write_concurrency: true])
    end

    began()

    spans = for span <- @spans, edge <- [:start, :stop, :exception], do: span ++ [edge]

    :telemetry.detach(@handler)

    :ok =
      :telemetry.attach_many(@handler, spans ++ @queries, &__MODULE__.handle_telemetry/4, nil)

    Process.send_after(self(), :tidy, @tidied_every_ms)

    {:ok, nil}
  end

  @doc "Forgets every figure recorded."
  @spec reset() :: :ok
  def reset, do: GenServer.call(__MODULE__, :reset)

  @impl GenServer
  def handle_call(:reset, _from, state) do
    Enum.each(@figures, &:ets.delete_all_objects/1)
    :ets.select_delete(@scans, [{{:_, :"$1"}, [{:is_integer, :"$1"}], [true]}])
    began()
    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info(:tidy, state) do
    tidy(System.os_time(:second))
    Process.send_after(self(), :tidy, @tidied_every_ms)
    {:noreply, state}
  end

  @doc "Drops what is older than the days kept, and what a process that died left unfinished."
  @spec tidy(integer()) :: :ok
  def tidy(now) do
    oldest = now - @days_kept * 86_400

    :ets.select_delete(@timeline, [
      {{{:"$1", :_}, :_}, [{:<, :"$1", div(oldest, @bucket_seconds)}], [true]}
    ])

    :ets.select_delete(@scans, [
      {{:_, :"$1"}, [{:is_integer, :"$1"}, {:<, :"$1", oldest * 1_000}], [true]}
    ])

    for {pid, _key} <- :ets.tab2list(@running),
        not Process.alive?(pid),
        do: :ets.delete(@running, pid)

    for {{_began, pid} = scan, nil} <- :ets.tab2list(@scans),
        not Process.alive?(pid),
        do: :ets.delete(@scans, scan)

    :ok
  end

  defp began, do: :ets.insert(@about, [{:since, now_ms()}, {:turned_away, 0}])

  @doc "When recording began, whether it is still going, and how many entries there was no room for."
  @spec about() :: %{since: integer(), recording?: boolean(), turned_away: non_neg_integer()}
  def about do
    [since: since] = :ets.lookup(@about, :since)
    [turned_away: turned_away] = :ets.lookup(@about, :turned_away)

    %{
      since: since,
      turned_away: turned_away,
      recording?: Enum.any?(:telemetry.list_handlers([]), &(&1.id == @handler))
    }
  end

  @doc "How many days the timeline reaches back."
  @spec days_kept() :: pos_integer()
  def days_kept, do: @days_kept

  @doc "Every kind of work recorded, with what it has cost."
  @spec works() :: [%{key: work_key(), cost: cost()}]
  def works do
    spreads = spreads()

    @steps
    |> :ets.tab2list()
    |> Enum.group_by(fn row -> row |> elem(0) |> elem(0) end)
    |> Enum.map(fn {key, rows} -> %{key: key, cost: cost(key, rows, spreads)} end)
  end

  @doc "One kind of work with its steps and its slowest run, or nil where none is recorded."
  @spec work(work_key()) ::
          %{
            key: work_key(),
            cost: cost(),
            steps: [%{step: step(), cost: cost()}],
            slowest_run: run() | nil
          }
          | nil
  def work(key) do
    case :ets.select(@steps, [{full(@steps, {key, :_}), [], [:"$_"]}]) do
      [] ->
        nil

      rows ->
        spreads = spreads()

        %{
          key: key,
          cost: cost(key, rows, spreads),
          steps: for(row <- rows, do: %{step: step(row), cost: step_cost(row, spreads)}),
          slowest_run: slowest_run(key)
        }
    end
  end

  defp step(row), do: row |> elem(0) |> elem(1)

  defp slowest_run(key) do
    case :ets.lookup(@slowest, key) do
      [{^key, _took, run}] -> run
      [] -> nil
    end
  end

  defp cost(key, rows, spreads) do
    timed = Enum.filter(rows, &run?(step(&1)))
    run = slowest_run(key)

    spread =
      Enum.reduce(timed, %{}, fn row, all ->
        Map.merge(all, Map.get(spreads, elem(row, 0), %{}), fn _slot, a, b -> a + b end)
      end)

    rows
    |> summed(timed, spread)
    |> Map.merge(%{slowest: run && run.took, slowest_at: run && run.began_at})
  end

  defp step_cost(row, spreads) do
    spread = Map.get(spreads, elem(row, 0), %{})
    timed? = elem(row, 1) > 0

    [row]
    |> summed([row], spread)
    |> Map.merge(%{slowest: if(timed?, do: elem(row, 4)), slowest_at: nil})
  end

  defp summed(rows, timed, spread) do
    runs = sum(timed, 1)
    split = %{running: sum(timed, 6), decoding: sum(timed, 7), waiting: sum(timed, 8)}
    failures = for row <- rows, at = elem(row, 12), do: at

    %{
      runs: if(runs > 0, do: runs),
      failed: sum(rows, 2),
      failed_at: Enum.max(failures, fn -> nil end),
      typical: median(spread),
      total: sum(timed, 3),
      queries: sum(rows, 5),
      run_queries: sum(timed, 5),
      database: sum(rows, 6) + sum(rows, 7) + sum(rows, 8),
      split: split,
      rows: sum(rows, 9),
      repeated: sum(rows, 10),
      repeated_time: sum(rows, 11),
      spread: spread
    }
  end

  defp sum(rows, place), do: Enum.sum_by(rows, &elem(&1, place))

  defp run?(step), do: step not in [:render, :message, :other]

  @doc "Every query recorded."
  @spec statements() :: [statement()]
  def statements, do: Enum.map(:ets.tab2list(@statements), &statement/1)

  @doc "One query by its identifier, or nil where none is recorded."
  @spec statement_of(String.t()) :: statement() | nil
  def statement_of(id) do
    case :ets.lookup(@statements, id) do
      [found] -> statement(found)
      [] -> nil
    end
  end

  @doc "How long each run of one query took."
  @spec spread_of(String.t()) :: spread()
  def spread_of(statement), do: Map.get(spreads(), statement, %{})

  defp statement(
         {id, repo, sql, at, runs, failed, running, decoding, waiting, slowest, rows, most_rows}
       ) do
    %{
      id: id,
      repo: repo,
      sql: sql,
      at: at,
      runs: runs,
      failed: failed,
      total: running + decoding + waiting,
      split: %{running: running, decoding: decoding, waiting: waiting},
      slowest: slowest,
      rows: rows,
      most_rows: most_rows
    }
  end

  @doc "What every step of every kind of work has asked."
  @spec askings() :: [asking()]
  def askings, do: askings({:_, :_})

  @doc "The queries one kind of work runs."
  @spec asked_by(work_key()) :: [asking()]
  def asked_by(key), do: askings({{key, :_}, :_})

  @doc "The kinds of work that run one query."
  @spec asking(String.t()) :: [asking()]
  def asking(statement), do: askings({:_, statement})

  defp askings(pattern) do
    for {{{work, step}, statement}, runs, total, slowest, rows, repeated, repeated_time} <-
          :ets.match_object(@askings, full(@askings, pattern)) do
      %{
        work: work,
        step: step,
        statement: statement,
        runs: runs,
        total: total,
        slowest: slowest,
        rows: rows,
        repeated: repeated,
        repeated_time: repeated_time
      }
    end
  end

  defp full(table, key), do: :_ |> Tuple.duplicate(@arity[table]) |> put_elem(0, key)

  @doc "Database time in microseconds, by the second each five minutes began and what asked for it."
  @spec timeline() :: %{integer() => %{kind() => pos_integer()}}
  def timeline do
    @timeline
    |> :ets.tab2list()
    |> Enum.group_by(
      fn {{bucket, _kind}, _took} -> bucket * @bucket_seconds end,
      fn {{_bucket, kind}, took} -> {kind, took} end
    )
    |> Map.new(fn {began, kinds} -> {began, Map.new(kinds)} end)
  end

  @doc "How many seconds one entry of the timeline covers."
  @spec bucket_seconds() :: pos_integer()
  def bucket_seconds, do: @bucket_seconds

  @doc "When each library scan began and ended, in milliseconds, the end nil while it runs."
  @spec scans() :: [{integer(), integer() | nil}]
  def scans do
    for {{began, pid}, ended} <- :ets.tab2list(@scans),
        ended != nil or Process.alive?(pid),
        do: {began, ended}
  end

  @doc false
  def handle_telemetry([:phoenix, :router_dispatch, :start], _measured, about, nil) do
    Process.delete(@frame)
    Process.delete(@mounted)
    opened(named([:phoenix, :router_dispatch], about))
  end

  def handle_telemetry(event, measured, about, nil) when event in @queries,
    do: queried(measured, about)

  def handle_telemetry(event, _measured, about, nil) do
    {span, [edge]} = Enum.split(event, -1)
    edge(edge, span, Process.get(@frame), about)
    :ok
  end

  defp edge(:start, [:phoenix, :live_view, :handle_params] = span, nil, about) do
    case Process.delete(@mounted) do
      nil -> opened(named(span, about))
      frame -> put_frame(%{frame | depth: 1})
    end
  end

  defp edge(:start, span, nil, about) do
    finish_mount()
    opened(named(span, about))
  end

  defp edge(:start, _span, frame, _about), do: put_frame(%{frame | depth: frame.depth + 1})

  defp edge(_ended, _span, nil, _about), do: :ok

  defp edge(:stop, [:phoenix, :live_view, :mount], %{depth: 1} = frame, about) do
    if addressed_next?(about.socket) do
      Process.delete(@frame)
      Process.put(@mounted, frame)
    else
      closed(frame, :stop)
    end
  end

  defp edge(ended, _span, %{depth: 1} = frame, _about), do: closed(frame, ended)
  defp edge(_ended, _span, frame, _about), do: put_frame(%{frame | depth: frame.depth - 1})

  defp addressed_next?(%{redirected: redirected}),
    do: redirected == nil and routed?(Process.get(@page))

  defp routed?("/" <> _route), do: true
  defp routed?(_module), do: false

  defp finish_mount do
    with %{} = frame <- Process.delete(@mounted), do: closed(frame, :stop)
  end

  defp put_frame(frame), do: Process.put(@frame, frame)

  defp opened({work, _step} = key) do
    began_at = now_ms()
    :ets.insert(@running, {self(), key})
    if scan?(work), do: :ets.insert(@scans, {{began_at, self()}, nil})

    put_frame(%{
      key: key,
      depth: 1,
      began: System.monotonic_time(),
      began_at: began_at,
      asked: %{},
      queries: 0,
      database: 0,
      longest: []
    })
  end

  defp scan?({:job, worker}), do: worker in @scanning
  defp scan?(_work), do: false

  defp closed(%{key: {work, step} = key} = frame, ended) do
    Process.delete(@frame)
    :ets.delete(@running, self())
    if scan?(work), do: :ets.insert(@scans, {{frame.began_at, self()}, now_ms()})

    took = microseconds(System.monotonic_time() - frame.began)

    if room?(@steps, key) do
      count(@steps, key, [{2, 1}, {4, took}], new_step(key))
      raise_to(@steps, key, 5, took)
      slotted(key, took)
      if ended == :exception, do: failed(key)
      if run?(step), do: slowest(work, took, frame)
    end
  end

  defp failed(key) do
    :ets.update_counter(@steps, key, {3, 1})
    :ets.update_element(@steps, key, {13, now_ms()})
  end

  defp slotted(owner, took) do
    slot = {owner, slot(took)}
    :ets.update_counter(@durations, slot, {2, 1}, {slot, 0})
  end

  defp slowest(work, took, frame) do
    {_work, step} = frame.key

    run = %{
      step: step,
      began_at: frame.began_at,
      took: took,
      queries: frame.queries,
      database: frame.database,
      longest: frame.longest |> longest(@kept_of_the_slowest_run) |> Enum.sort_by(& &1.offset)
    }

    unless :ets.insert_new(@slowest, {work, took, run}) do
      :ets.select_replace(@slowest, [
        {{work, :"$1", :_}, [{:<, :"$1", took}], [{{{:element, 1, :"$_"}, took, {:const, run}}}]}
      ])
    end
  end

  defp longest(queries, count), do: queries |> Enum.sort_by(& &1.took, :desc) |> Enum.take(count)

  defp queried(measured, about) do
    split = [
      part(measured, :query_time),
      part(measured, :decode_time),
      part(measured, :queue_time)
    ]

    took = Enum.sum(split)
    at = line_of(about.stacktrace)
    id = identifier(about.repo, about.query, at)
    {rows, failed} = returned(about.result)
    {key, repeated} = asked(id, :erlang.phash2(about.params, 4_294_967_296), took)

    if room?(@statements, id), do: stated(id, about, at, split, took, rows, failed)
    if room?(@steps, key), do: asked_in(key, split, took, rows, repeated)

    if room?(@askings, {key, id}) do
      new = {{key, id}, 0, 0, 0, 0, 0, 0}
      spent = repeated * took
      increments = [{2, 1}, {3, took}, {5, rows}, {6, repeated}, {7, spent}]
      count(@askings, {key, id}, increments, new)
      raise_to(@askings, {key, id}, 4, took)
    end

    passed(key, took)
  end

  defp part(measured, which), do: measured |> Map.get(which, 0) |> microseconds()

  defp identifier(repo, sql, at) do
    [inspect(repo), 0, sql, 0, at || ""]
    |> :erlang.md5()
    |> Base.encode16(case: :lower)
  end

  defp stated(id, about, at, [running, decoding, waiting], took, rows, failed) do
    count(
      @statements,
      id,
      [{5, 1}, {6, failed}, {7, running}, {8, decoding}, {9, waiting}, {11, rows}],
      {id, about.repo, about.query, at, 0, 0, 0, 0, 0, 0, 0, 0}
    )

    raise_to(@statements, id, 10, took)
    raise_to(@statements, id, 12, rows)
    slotted(id, took)
  end

  defp asked_in(key, [running, decoding, waiting], took, rows, repeated) do
    increments = [
      {6, 1},
      {7, running},
      {8, decoding},
      {9, waiting},
      {10, rows},
      {11, repeated},
      {12, repeated * took}
    ]

    count(@steps, key, increments, new_step(key))
  end

  defp passed({{kind, _name}, _step}, took) do
    place = {div(System.os_time(:second), @bucket_seconds), kind}
    :ets.update_counter(@timeline, place, {2, took}, {place, 0})
    :ok
  end

  defp asked(id, values, took) do
    case Process.get(@frame) do
      nil ->
        {unframed(), 0}

      %{key: key, asked: asked} = frame ->
        query = {id, values}
        repeat? = is_map_key(asked, query)

        asked =
          if repeat? or map_size(asked) >= @distinct_in_one_run,
            do: asked,
            else: Map.put(asked, query, true)

        offset = microseconds(System.monotonic_time() - frame.began) - took
        ran = %{statement: id, offset: max(offset, 0), took: took, repeat?: repeat?}

        put_frame(%{
          frame
          | asked: asked,
            queries: frame.queries + 1,
            database: frame.database + took,
            longest: held([ran | frame.longest])
        })

        {key, if(repeat?, do: 1, else: 0)}
    end
  end

  defp held(queries) when length(queries) < @kept_while_running, do: queries
  defp held(queries), do: longest(queries, div(@kept_while_running, 2))

  defp unframed, do: asked_for_by_another() || labelled(Process.get(:"$process_label"))

  defp asked_for_by_another do
    Enum.find_value(Process.get(:"$callers", []), fn caller ->
      case :ets.lookup(@running, caller) do
        [{^caller, key}] -> key
        [] -> nil
      end
    end)
  end

  defp labelled({Phoenix.LiveView, view, _topic}),
    do: {{:page, Process.get(@page) || short(view)}, :message}

  defp labelled({Phoenix.Channel, channel, _topic}), do: {{:page, short(channel)}, :message}
  defp labelled(_other), do: {{:background, "Background"}, :other}

  defp named([:phoenix, :router_dispatch], %{phoenix_live_view: _view, route: route}),
    do: {{:page, route}, :request}

  defp named([:phoenix, :router_dispatch], %{route: "/rest/:endpoint" = route} = about) do
    endpoint = String.replace_suffix(about.path_params["endpoint"], ".view", "")
    known? = endpoint in SubsonicController.endpoints()

    {{:app, if(known?, do: endpoint, else: route)}, :request}
  end

  defp named([:phoenix, :router_dispatch], %{conn: conn, route: route}),
    do: {{:request, "#{conn.method} #{route}"}, :request}

  defp named([:oban, :job], %{job: job}),
    do: {{:job, job.worker |> String.split(".") |> List.last()}, :job}

  defp named([:phoenix, :live_component, :handle_event], %{component: component} = about),
    do: {{:page, Process.get(@page) || short(component)}, {:event, about.event}}

  defp named([:phoenix, :live_view, step], %{socket: socket, uri: uri}) do
    page = addressed(uri) || short(socket.view)
    Process.put(@page, page)
    {{:page, page}, if(step == :mount, do: :mount, else: :patch)}
  end

  defp named([:phoenix, :live_view, step], %{socket: socket} = about),
    do: {{:page, Process.get(@page) || short(socket.view)}, live_step(step, about)}

  defp live_step(:handle_event, %{event: event}), do: {:event, event}
  defp live_step(:render, _about), do: :render

  defp addressed(nil), do: nil

  defp addressed(uri) do
    %URI{path: path, host: host} = URI.parse(uri)

    case Phoenix.Router.route_info(PluteusWeb.Router, "GET", path || "/", host) do
      %{route: route} -> route
      :error -> nil
    end
  end

  defp short(module), do: module |> Module.split() |> List.last()

  defp returned({:ok, %{num_rows: rows}}) when is_integer(rows), do: {rows, 0}
  defp returned({:ok, _result}), do: {0, 0}
  defp returned({:error, _reason}), do: {0, 1}

  defp line_of(nil) do
    {:current_stacktrace, stacktrace} = Process.info(self(), :current_stacktrace)
    line_of(stacktrace)
  end

  defp line_of(stacktrace) do
    Enum.find_value(stacktrace, fn {module, _function, _arity, place} ->
      if module not in [__MODULE__ | @repos] and ours?(module) and place[:file],
        do: "#{place[:file]}:#{place[:line]}"
    end)
  end

  defp ours?(module), do: String.starts_with?(Atom.to_string(module), "Elixir.Pluteus")

  defp new_step(key), do: {key, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, nil}

  defp count(table, key, increments, new), do: :ets.update_counter(table, key, increments, new)

  defp raise_to(table, key, position, value) do
    held = :ets.lookup_element(table, key, position, value)

    if value > held do
      row = List.to_tuple(for place <- 1..@arity[table], do: :"$#{place}")
      match = row |> put_elem(0, key) |> put_elem(position - 1, held)
      raised = row |> put_elem(0, {:element, 1, :"$_"}) |> put_elem(position - 1, value)

      replaced = :ets.select_replace(table, [{match, [], [{raised}]}])

      if replaced == 0, do: raise_to(table, key, position, value)
    end
  end

  defp room?(table, key) do
    if :ets.member(table, key) or :ets.info(table, :size) < @capacity[table] do
      true
    else
      :ets.update_counter(@about, :turned_away, 1)
      false
    end
  end

  defp now_ms, do: System.os_time(:millisecond)

  defp microseconds(native), do: System.convert_time_unit(native, :native, :microsecond)

  @slots_per_doubling 4

  @doc "The shortest and the longest time in microseconds a slot of a spread holds."
  @spec bounds(integer()) :: {float(), float()}
  def bounds(slot) do
    {:math.pow(2, slot / @slots_per_doubling), :math.pow(2, (slot + 1) / @slots_per_doubling)}
  end

  @doc "The slot of a spread a time in microseconds falls in."
  @spec slot(non_neg_integer()) :: non_neg_integer()
  def slot(took), do: trunc(:math.log2(max(took, 1)) * @slots_per_doubling)

  defp midpoint(slot), do: round(:math.pow(2, (slot + 0.5) / @slots_per_doubling))

  defp spreads do
    @durations
    |> :ets.tab2list()
    |> Enum.group_by(fn {{owner, _slot}, _runs} -> owner end, fn {{_owner, slot}, runs} ->
      {slot, runs}
    end)
    |> Map.new(fn {owner, slots} -> {owner, Map.new(slots)} end)
  end

  defp median(spread) when spread == %{}, do: nil

  defp median(spread) do
    half = spread |> Map.values() |> Enum.sum() |> Kernel./(2)

    spread
    |> Enum.sort()
    |> Enum.reduce_while(0, fn {slot, runs}, passed ->
      if passed + runs >= half, do: {:halt, midpoint(slot)}, else: {:cont, passed + runs}
    end)
  end
end
