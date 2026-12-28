defmodule PluteusWeb.Performance do
  @moduledoc "What each page, action, request and job costs, and the queries behind it, held in memory since the app started."

  use GenServer

  alias PluteusWeb.SubsonicController

  @works __MODULE__.Works
  @durations __MODULE__.Durations
  @statements __MODULE__.Statements
  @askings __MODULE__.Askings
  @about __MODULE__.About
  @tables [@works, @durations, @statements, @askings, @about]

  @capacity %{@works => 500, @statements => 2_000, @askings => 10_000}
  @distinct_in_one_run 5_000

  @handler "performance"
  @frame :pluteus_performance_frame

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

  @typedoc "A page load, a page's action, a request or a job, by kind and name."
  @type key :: {:request | :page | :job | :other, String.t()}

  @typedoc "What one kind of work has cost, in microseconds. Runs and times are nil where only its queries are seen."
  @type work :: %{
          key: key(),
          runs: pos_integer() | nil,
          failed: non_neg_integer(),
          typical: non_neg_integer() | nil,
          slowest: non_neg_integer() | nil,
          total: non_neg_integer() | nil,
          queries: non_neg_integer(),
          database: non_neg_integer(),
          rows: non_neg_integer(),
          repeated: non_neg_integer()
        }

  @typedoc "What one query has cost, in microseconds, from the line that runs it."
  @type statement :: %{
          id: String.t(),
          sql: String.t(),
          at: String.t() | nil,
          runs: non_neg_integer(),
          failed: non_neg_integer(),
          total: non_neg_integer(),
          slowest: non_neg_integer(),
          rows: non_neg_integer(),
          most_rows: non_neg_integer()
        }

  @typedoc "What one query has cost within one kind of work."
  @type asking :: %{
          key: key(),
          statement: String.t(),
          runs: non_neg_integer(),
          total: non_neg_integer(),
          slowest: non_neg_integer(),
          rows: non_neg_integer(),
          repeated: non_neg_integer()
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

    {:ok, nil}
  end

  @doc "Forgets everything recorded."
  @spec reset() :: :ok
  def reset, do: GenServer.call(__MODULE__, :reset)

  @impl GenServer
  def handle_call(:reset, _from, state) do
    Enum.each(@tables -- [@about], &:ets.delete_all_objects/1)
    began()
    {:reply, :ok, state}
  end

  defp began, do: :ets.insert(@about, [{:since, DateTime.utc_now()}, {:turned_away, 0}])

  @doc "When recording began, whether it is still going, and how many distinct things there was no room for."
  @spec about() :: %{
          since: DateTime.t(),
          recording?: boolean(),
          turned_away: non_neg_integer()
        }
  def about do
    [since: since] = :ets.lookup(@about, :since)
    [turned_away: turned_away] = :ets.lookup(@about, :turned_away)

    %{
      since: since,
      turned_away: turned_away,
      recording?: Enum.any?(:telemetry.list_handlers([]), &(&1.id == @handler))
    }
  end

  @doc "Every kind of work recorded."
  @spec works() :: [work()]
  def works do
    typical = typical()

    for {key, runs, failed, total, slowest, queries, database, rows, repeated} <-
          :ets.tab2list(@works) do
      timed? = runs > 0

      %{
        key: key,
        runs: if(timed?, do: runs),
        failed: failed,
        typical: typical[key],
        slowest: if(timed?, do: slowest),
        total: if(timed?, do: total),
        queries: queries,
        database: database,
        rows: rows,
        repeated: repeated
      }
    end
  end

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

  defp statement({id, sql, at, runs, failed, total, slowest, rows, most_rows}) do
    %{
      id: id,
      sql: sql,
      at: at,
      runs: runs,
      failed: failed,
      total: total,
      slowest: slowest,
      rows: rows,
      most_rows: most_rows
    }
  end

  @doc "The queries one kind of work runs."
  @spec asked_by(key()) :: [asking()]
  def asked_by(key), do: askings({key, :_})

  @doc "The kinds of work that run one query."
  @spec asking(String.t()) :: [asking()]
  def asking(statement), do: askings({:_, statement})

  defp askings(pattern) do
    for {{key, statement}, runs, total, slowest, rows, repeated} <-
          :ets.match_object(@askings, {pattern, :_, :_, :_, :_, :_}) do
      %{
        key: key,
        statement: statement,
        runs: runs,
        total: total,
        slowest: slowest,
        rows: rows,
        repeated: repeated
      }
    end
  end

  @doc false
  def handle_telemetry([:phoenix, :router_dispatch, :start], _measured, about, nil) do
    Process.delete(@frame)
    opened(named([:phoenix, :router_dispatch], about))
  end

  def handle_telemetry(event, measured, about, nil) when event in @queries,
    do: queried(measured, about)

  def handle_telemetry(event, measured, about, nil) do
    {span, [edge]} = Enum.split(event, -1)

    case {edge, Process.get(@frame)} do
      {:start, nil} -> opened(named(span, about))
      {:start, frame} -> Process.put(@frame, %{frame | depth: frame.depth + 1})
      {_ended, nil} -> :ok
      {_ended, %{depth: 1} = frame} -> closed(frame, microseconds(measured.duration), edge)
      {_ended, frame} -> Process.put(@frame, %{frame | depth: frame.depth - 1})
    end

    :ok
  end

  defp opened(key), do: Process.put(@frame, %{key: key, depth: 1, asked: %{}})

  defp closed(%{key: key}, duration, edge) do
    Process.delete(@frame)

    if room?(@works, key) do
      failed = if edge == :exception, do: 1, else: 0

      count(@works, key, [{2, 1}, {3, failed}, {4, duration}], new_work(key))
      raise_to(@works, key, 5, duration)

      slot = {key, slot(duration)}
      :ets.update_counter(@durations, slot, {2, 1}, {slot, 0})
    end
  end

  defp queried(measured, about) do
    took = microseconds(measured.total_time)
    at = line_of(about.stacktrace)
    id = Base.encode16(:erlang.md5([about.query, 0, at || ""]), case: :lower)
    {rows, failed} = returned(about.result)
    {key, repeated} = asked({id, :erlang.phash2(about.params, 4_294_967_296)})

    if room?(@statements, id) do
      count(
        @statements,
        id,
        [{4, 1}, {5, failed}, {6, took}, {8, rows}],
        {id, about.query, at, 0, 0, 0, 0, 0, 0}
      )

      raise_to(@statements, id, 7, took)
      raise_to(@statements, id, 9, rows)
    end

    if room?(@works, key),
      do: count(@works, key, [{6, 1}, {7, took}, {8, rows}, {9, repeated}], new_work(key))

    if room?(@askings, {key, id}) do
      new = {{key, id}, 0, 0, 0, 0, 0}
      count(@askings, {key, id}, [{2, 1}, {3, took}, {5, rows}, {6, repeated}], new)
      raise_to(@askings, {key, id}, 4, took)
    end

    :ok
  end

  defp asked(query) do
    case Process.get(@frame) do
      nil ->
        {unframed(), 0}

      %{key: key, asked: asked} when is_map_key(asked, query) ->
        {key, 1}

      %{key: key, asked: asked} = frame ->
        if map_size(asked) < @distinct_in_one_run,
          do: Process.put(@frame, %{frame | asked: Map.put(asked, query, true)})

        {key, 0}
    end
  end

  defp unframed do
    case Process.get(:"$process_label") do
      {Phoenix.LiveView, view, _topic} -> {:page, "#{short(view)} message"}
      {Phoenix.Channel, channel, _topic} -> {:page, "#{short(channel)} message"}
      _unlabelled -> {:other, "Background"}
    end
  end

  defp named(
         [:phoenix, :router_dispatch],
         %{conn: conn, route: "/rest/:endpoint" = route} = about
       ) do
    endpoint = String.replace_suffix(about.path_params["endpoint"], ".view", "")

    if endpoint in SubsonicController.endpoints(),
      do: {:request, "#{conn.method} /rest/#{endpoint}"},
      else: {:request, "#{conn.method} #{route}"}
  end

  defp named([:phoenix, :router_dispatch], %{conn: conn, route: route}),
    do: {:request, "#{conn.method} #{route}"}

  defp named([:oban, :job], %{job: job}),
    do: {:job, job.worker |> String.split(".") |> List.last()}

  defp named([:phoenix, :live_component, :handle_event], %{component: component, event: event}),
    do: {:page, "#{short(component)} #{event}"}

  defp named([:phoenix, :live_view, :handle_event], %{socket: socket, event: event}),
    do: {:page, "#{page(socket)} #{event}"}

  defp named([:phoenix, :live_view, step], %{socket: socket}),
    do: {:page, "#{page(socket)} #{step}"}

  defp page(%{view: view, assigns: assigns}) do
    case assigns[:live_action] do
      nil -> short(view)
      action -> "#{short(view)} #{action}"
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

  defp new_work(key), do: {key, 0, 0, 0, 0, 0, 0, 0, 0}

  defp count(table, key, increments, new), do: :ets.update_counter(table, key, increments, new)

  defp raise_to(table, key, position, value) do
    held = :ets.lookup_element(table, key, position, value)

    if value > held do
      row = List.to_tuple(for place <- 1..arity(table), do: :"$#{place}")
      match = row |> put_elem(0, key) |> put_elem(position - 1, held)
      raised = row |> put_elem(0, {:element, 1, :"$_"}) |> put_elem(position - 1, value)

      replaced = :ets.select_replace(table, [{match, [], [{raised}]}])

      if replaced == 0, do: raise_to(table, key, position, value)
    end
  end

  defp arity(@works), do: 9
  defp arity(@statements), do: 9
  defp arity(@askings), do: 6

  defp room?(table, key) do
    if :ets.member(table, key) or :ets.info(table, :size) < @capacity[table] do
      true
    else
      :ets.update_counter(@about, :turned_away, 1)
      false
    end
  end

  defp microseconds(native), do: System.convert_time_unit(native, :native, :microsecond)

  @slots_per_doubling 4

  defp slot(duration), do: trunc(:math.log2(max(duration, 1)) * @slots_per_doubling)

  defp midpoint(slot), do: round(:math.pow(2, (slot + 0.5) / @slots_per_doubling))

  defp typical do
    @durations
    |> :ets.tab2list()
    |> Enum.group_by(fn {{key, _slot}, _runs} -> key end, fn {{_key, slot}, runs} ->
      {slot, runs}
    end)
    |> Map.new(fn {key, slots} -> {key, median(slots)} end)
  end

  defp median(slots) do
    half = slots |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> Kernel./(2)

    slots
    |> Enum.sort()
    |> Enum.reduce_while(0, fn {slot, runs}, passed ->
      if passed + runs >= half, do: {:halt, midpoint(slot)}, else: {:cont, passed + runs}
    end)
  end
end
