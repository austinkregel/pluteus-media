defmodule PluteusWeb.Performance.Pages do
  @moduledoc "The performance pages: the overview, one kind of work, and one query."

  use PluteusWeb, :html

  import PluteusWeb.Performance.Charts

  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Reading
  alias PluteusWeb.Performance.Sql
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @lines_shown 12
  @steps_shown 24

  @works [
    {"name", :name, "Name"},
    {"typical", :typical, "Typical"},
    {"slowest", :slowest, "Slowest"},
    {"queries", :queries, "Queries"},
    {"database", :database, "Database time"}
  ]

  @queries [
    {"at", :at, "Query"},
    {"runs", :runs, "Runs"},
    {"average", :average, "Average"},
    {"slowest", :slowest, "Slowest"},
    {"rows", :rows, "Rows per run"},
    {"database", :database, "Database time"}
  ]

  @asked [
    {"at", :at, "Query"},
    {"per_run", :per_run, "Per run"},
    {"repeated", :repeated, "Repeats"},
    {"average", :average, "Average"},
    {"slowest", :slowest, "Slowest"},
    {"rows", :rows, "Rows per run"},
    {"database", :database, "Database time"}
  ]

  @doc "The figures each list is ordered by: its name in an address, in a row, and on the page."
  @spec orders(:works | :queries | :asked) :: [{String.t(), atom(), String.t()}]
  def orders(:works), do: @works
  def orders(:queries), do: @queries
  def orders(:asked), do: @asked

  attr :about, :map, required: true
  attr :now, :integer, required: true
  attr :tiles, :map, required: true
  attr :list, :map, required: true
  attr :counts, :map, required: true

  def overview(assigns) do
    ~H"""
    <.heading trail={[{"Settings", ~p"/settings"}]} title="Performance">
      <:facts>
        <span id="performance-since">
          Since {Figures.moment(@about.since)} · {Figures.elapsed(@about.since, @now)}
        </span>
        <span :if={!@about.recording?} id="performance-stopped" class={Standing.wash(:error)}>
          Stopped recording
        </span>
        <span
          :if={@about.turned_away > 0}
          id="performance-full"
          class={Standing.wash(:warning)}
        >
          Full · {Figures.counted(@about.turned_away, "entry", "entries")} not kept
        </span>
      </:facts>
      <:actions>
        <.button id="performance-clear" type="button" phx-click="clear">Clear figures</.button>
      </:actions>
    </.heading>

    <div class="mt-6 grid grid-cols-2 gap-3 xl:grid-cols-4">
      <.tile
        id="performance-slowest-page"
        label="Slowest page"
        value={Figures.time(@tiles.slowest_page && @tiles.slowest_page.slowest)}
        under={
          @tiles.slowest_page &&
            "#{@tiles.slowest_page.name} · #{Figures.clock(@tiles.slowest_page.slowest_at, @now)}"
        }
        to={@tiles.slowest_page && work_path(@tiles.slowest_page.key)}
      />
      <.tile
        id="performance-slowest-query"
        label="Slowest query"
        value={Figures.time(@tiles.slowest_query && @tiles.slowest_query.slowest)}
        under={@tiles.slowest_query && Figures.short_place(@tiles.slowest_query.at)}
        to={@tiles.slowest_query && ~p"/settings/performance/query/#{@tiles.slowest_query.id}"}
      >
        <.meter
          :if={@tiles.slowest_query && @tiles.slowest_query.limit}
          took={@tiles.slowest_query.slowest}
          limit={@tiles.slowest_query.limit}
        />
      </.tile>
      <.tile
        id="performance-repeats"
        label="Spent on repeats"
        value={if @tiles.repeats, do: Figures.time(@tiles.repeats.spent), else: "None"}
        under={@tiles.repeats && repeats_said(@tiles.repeats)}
        to={@tiles.repeats && work_path(@tiles.repeats.work)}
      />
      <.tile
        id="performance-failed"
        label="Failed"
        value={Figures.count(@tiles.failed)}
        under={
          @tiles.last_failed &&
            "#{@tiles.last_failed.name} · #{Figures.clock(@tiles.last_failed.failed_at, @now)}"
        }
        to={@tiles.last_failed && work_path(@tiles.last_failed.key)}
      />
    </div>

    <.timeline
      id="performance-timeline"
      timeline={Reading.timeline(@about.since, @now, 72, 8)}
      class="mt-6 hidden sm:block"
    />
    <.timeline
      id="performance-timeline-narrow"
      timeline={Reading.timeline(@about.since, @now, 24, 4)}
      class="mt-6 sm:hidden"
    />

    <div class="mt-6 flex flex-wrap items-center justify-between gap-3">
      <nav aria-label="Figures" class="flex max-sm:w-full gap-1 rounded-md bg-surface-base p-1">
        <.tab id="performance-works-tab" at={:works} list={@list} count={@counts.works}>
          Pages and jobs
        </.tab>
        <.tab id="performance-queries-tab" at={:queries} list={@list} count={@counts.queries}>
          Queries
        </.tab>
      </nav>
      <form
        id="performance-find"
        role="search"
        phx-change="find"
        phx-submit="find"
        class="relative max-sm:w-full sm:w-72"
      >
        <.icon
          name="hero-magnifying-glass-mini"
          class="pointer-events-none absolute start-3 top-1/2 -translate-y-1/2 text-on-surface-muted"
        />
        <input
          id="performance-find-field"
          type="search"
          name="find"
          value={@list.find}
          phx-debounce="200"
          autocomplete="off"
          aria-label={sought(@list.show)}
          placeholder={sought(@list.show)}
          class={[
            "min-h-control-height w-full rounded-md bg-fill-subtle ps-10 pe-3 text-body-md",
            "text-on-surface-strong placeholder:text-on-surface-muted",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}
        />
      </form>
    </div>

    <p
      :if={@list.rows == []}
      id="performance-none"
      class={[ground(), "mt-6 px-4 py-3 text-body-md text-on-surface-muted"]}
    >
      {none_said(@list, @counts)}
    </p>
    <.works :if={@list.show == :works and @list.rows != []} list={@list} />
    <.queries :if={@list.show == :queries and @list.rows != []} list={@list} />
    """
  end

  defp repeats_said(repeats) do
    place =
      if repeats.statement, do: Figures.short_place(repeats.statement.at), else: "Not recorded"

    "#{Figures.name(repeats.work)} · #{place}"
  end

  defp sought(:works), do: "Find a page or job"
  defp sought(:queries), do: "Find a query or file"

  @doc "What a search of a list found, or nothing where none was made."
  @spec found_said(map(), map()) :: String.t()
  def found_said(%{find: ""}, _counts), do: ""
  def found_said(%{found: 0} = list, counts), do: none_said(list, counts)

  def found_said(%{show: :works, found: found}, _counts),
    do: Figures.counted(found, "page or job", "pages and jobs")

  def found_said(%{show: :queries, found: found}, _counts),
    do: Figures.counted(found, "query", "queries")

  defp none_said(%{show: show} = list, counts) do
    cond do
      Map.fetch!(counts, show) == 0 -> "Nothing recorded yet"
      show == :works -> "No page or job named “#{Words.isolated(list.find)}”"
      show == :queries -> "No query or file matches “#{Words.isolated(list.find)}”"
    end
  end

  attr :id, :string, required: true
  attr :at, :atom, required: true
  attr :list, :map, required: true
  attr :count, :integer, required: true
  slot :inner_block, required: true

  defp tab(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={overview_path(%{show: @at})}
      aria-current={if @at == @list.show, do: "page"}
      class={[
        "group inline-flex min-h-control-height items-center justify-center gap-2 rounded-sm px-3 text-body-sm max-sm:grow",
        "border-[length:var(--sys-border-width-component)] border-transparent text-on-surface-muted",
        "hover:text-on-surface-strong aria-[current=page]:border-border-strong",
        "aria-[current=page]:bg-surface-raised aria-[current=page]:text-on-surface-strong"
      ]}
    >
      <.icon
        name="hero-check-circle-micro"
        class="hidden shrink-0 group-aria-[current=page]:block"
      />
      {render_slot(@inner_block)}
      <span class="tabular-nums text-on-surface-muted">{Figures.count(@count)}</span>
    </.link>
    """
  end

  attr :list, :map, required: true

  defp works(assigns) do
    ~H"""
    <div id="performance-works" class={[ground(), "mt-6 hidden xl:block"]}>
      <div class={[
        "px-4 py-2",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <.split_legend id="performance-works-legend" />
      </div>
      <.table id="performance-works-table" rows={@list.rows} inset>
        <:col :let={work} label="Name" key="name" {sorting(@list, "name")}>
          <.work_name id={"performance-work-#{slug(work.key)}"} work={work} />
        </:col>
        <:col :let={work} label="Runs, 1 ms to 4 min">
          <.small_histogram
            :if={work.runs}
            id={"performance-spread-#{slug(work.key)}"}
            spread={work.spread}
          />
          <span :if={!work.runs}>–</span>
        </:col>
        <:col :let={work} label="Typical" key="typical" end {sorting(@list, "typical")}>
          {Figures.time(work.typical)}
        </:col>
        <:col :let={work} label="Slowest" key="slowest" end {sorting(@list, "slowest")}>
          {Figures.time(work.slowest)}
        </:col>
        <:col :let={work} label="A typical run">
          <span :if={work.runs} class="block w-32"><.split parts={work.parts} /></span>
          <span :if={!work.runs}>–</span>
        </:col>
        <:col :let={work} label="Queries" key="queries" end {sorting(@list, "queries")}>
          {Figures.count(work.queries)}
        </:col>
        <:col :let={work} label="Database time" key="database" end {sorting(@list, "database")}>
          <.share took={work.database} all={work.all} />
        </:col>
      </.table>
      <.shown
        id="performance-works-list"
        shown={length(@list.rows)}
        of={@list.found}
        more={more(@list)}
      />
    </div>

    <div id="performance-works-narrow" class="mt-4 xl:hidden">
      <.order id="performance-works-order" by={@list.by} options={options(:works)} />
      <.split_legend id="performance-works-legend-narrow" />
      <ul class="mt-3">
        <li
          :for={work <- @list.rows}
          class="border-t-[length:var(--sys-border-width-hairline)] border-border-subtle py-3"
        >
          <div class="flex items-start justify-between gap-3">
            <.work_name
              id={"performance-work-#{slug(work.key)}-narrow"}
              work={work}
              times
              beside={@list.field}
            />
            <.beside label={@list.label} value={shown_by(work, @list.field)} />
          </div>
          <span :if={work.runs} class="mt-2 block"><.split parts={work.parts} class="h-1" /></span>
        </li>
      </ul>
      <.shown
        id="performance-works-list-narrow"
        shown={length(@list.rows)}
        of={@list.found}
        more={more(@list)}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :work, :map, required: true
  attr :times, :boolean, default: false
  attr :beside, :atom, default: nil, doc: "the figure shown beside the name"

  defp work_name(assigns) do
    ~H"""
    <span class="flex min-w-0 items-baseline gap-2">
      <.dot kind={@work.kind} />
      <span class="flex min-w-0 flex-col">
        <span class="flex flex-wrap items-center gap-x-2">
          <.link
            id={@id}
            patch={work_path(@work.key)}
            class="inline-flex min-h-control-height items-center break-all text-body-md text-on-surface-strong hover:underline"
          >
            {@work.name}
          </.link>
          <span :if={@work.failed > 0} class={Standing.wash(:error)}>
            {Figures.count(@work.failed)} failed
          </span>
        </span>
        <span class="text-caption text-on-surface-muted">
          {besides(work_facts(@work, @times), @beside)}
        </span>
      </span>
    </span>
    """
  end

  defp work_facts(%{runs: nil} = work, _times), do: [kind: Figures.kind(work.kind)]

  defp work_facts(work, false), do: [kind: Figures.kind(work.kind), runs: runs(work.runs)]

  defp work_facts(work, true) do
    work_facts(work, false) ++
      [
        typical: "#{Figures.time(work.typical)} typical",
        slowest: "#{Figures.time(work.slowest)} slowest"
      ]
  end

  attr :label, :string, required: true
  attr :value, :string, required: true

  defp beside(assigns) do
    ~H"""
    <span class="flex shrink-0 flex-col items-end">
      <span class="text-body-md tabular-nums text-on-surface-strong">{@value}</span>
      <span class="text-caption text-on-surface-muted">{@label}</span>
    </span>
    """
  end

  attr :list, :map, required: true

  defp queries(assigns) do
    ~H"""
    <div id="performance-queries" class={[ground(), "mt-6 hidden xl:block"]}>
      <.table id="performance-queries-table" rows={@list.rows} inset>
        <:col :let={query} label="Query" key="at" {sorting(@list, "at")}>
          <.query_name id={"performance-query-#{query.id}"} query={query} />
        </:col>
        <:col :let={query} label="Run by">
          <span class="text-on-surface-muted" title={Enum.join(query.by, ", ")}>{by(query.by)}</span>
        </:col>
        <:col :let={query} label="Runs" key="runs" end {sorting(@list, "runs")}>
          {Figures.count(query.runs)}
        </:col>
        <:col :let={query} label="Average" key="average" end {sorting(@list, "average")}>
          {Figures.time(query.average)}
        </:col>
        <:col :let={query} label="Slowest" key="slowest" end {sorting(@list, "slowest")}>
          {Figures.time(query.slowest)}
        </:col>
        <:col :let={query} label="Rows per run" key="rows" end {sorting(@list, "rows")}>
          {Figures.count(query.rows)}
        </:col>
        <:col :let={query} label="Database time" key="database" end {sorting(@list, "database")}>
          <.share took={query.database} all={query.all} />
        </:col>
      </.table>
      <.shown
        id="performance-queries-list"
        shown={length(@list.rows)}
        of={@list.found}
        more={more(@list)}
      />
    </div>

    <.query_list
      id="performance-queries"
      list={@list}
      options={options(:queries)}
      facts={&query_facts/1}
      class="mt-4"
    />
    """
  end

  defp query_facts(query) do
    [
      by: by(query.by),
      runs: runs(query.runs),
      average: "#{Figures.time(query.average)} average"
    ]
  end

  defp asked_facts(query) do
    [
      per_run: if(query.per_run, do: "#{per_run(query.per_run)} per run"),
      average: "#{Figures.time(query.average)} average",
      repeated: if(query.repeated > 0, do: Figures.counted(query.repeated, "repeat", "repeats"))
    ]
  end

  defp besides(facts, field) do
    Enum.map_join(
      Enum.reject(facts, fn {name, said} -> name == field or said == nil end),
      " · ",
      &elem(&1, 1)
    )
  end

  attr :id, :string, required: true
  attr :list, :map, required: true
  attr :options, :list, required: true
  attr :class, :any, default: nil
  attr :facts, :any, required: true, doc: "what is said of a query, each by the figure it says"

  defp query_list(assigns) do
    ~H"""
    <div id={"#{@id}-narrow"} class={["xl:hidden", @class]}>
      <.order id={"#{@id}-order"} by={@list.by} options={@options} />
      <ul>
        <li
          :for={query <- @list.rows}
          class="border-t-[length:var(--sys-border-width-hairline)] border-border-subtle py-3"
        >
          <div class="flex items-start justify-between gap-3">
            <span class="flex min-w-0 flex-col">
              <span class="flex flex-wrap items-center gap-x-2">
                <.link
                  id={"#{@id}-#{query.id}-narrow"}
                  patch={~p"/settings/performance/query/#{query.id}"}
                  class="inline-flex min-h-control-height items-center break-all text-body-md text-on-surface-strong hover:underline"
                >
                  {Figures.place(query.at)}
                </.link>
                <.which which={query.which} />
              </span>
              <span class="text-caption text-on-surface-muted">
                {besides(@facts.(query), @list.field)}
              </span>
            </span>
            <.beside label={@list.label} value={shown_by(query, @list.field)} />
          </div>
          <div class="mt-2"><.share_bar took={query.database} all={query.all} /></div>
        </li>
      </ul>
      <.shown
        id={"#{@id}-list-narrow"}
        shown={length(@list.rows)}
        of={@list.found}
        more={more(@list)}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :query, :map, required: true

  defp query_name(assigns) do
    ~H"""
    <span class="flex w-80 flex-col">
      <span class="flex flex-wrap items-center gap-x-2">
        <.link
          id={@id}
          patch={~p"/settings/performance/query/#{@query.id}"}
          class="inline-flex min-h-control-height items-center break-all text-body-md text-on-surface-strong hover:underline"
        >
          {Figures.place(@query.at)}
        </.link>
        <.which which={@query.which} />
        <span :if={@query.failed > 0} class={Standing.wash(:error)}>
          {Figures.count(@query.failed)} failed
        </span>
      </span>
      <span dir="ltr" class="truncate font-mono text-caption text-on-surface-muted">
        {@query.excerpt}
      </span>
    </span>
    """
  end

  attr :key, :any, required: true
  attr :work, :map, required: true, doc: "from `PluteusWeb.Performance.work/1`, or nil"
  attr :list, :map, required: true
  attr :all, :integer, required: true

  def work(%{work: nil} = assigns) do
    ~H"""
    <.heading trail={trail()} title={Figures.name(@key)}>
      <:facts>
        <span id="performance-unrecorded" class={Standing.wash(:warning)}>Not recorded</span>
      </:facts>
    </.heading>
    """
  end

  def work(assigns) do
    {kind, name} = assigns.key
    row = Reading.row(assigns.work.cost, assigns.all)
    run = assigns.work.slowest_run

    assigns =
      assign(assigns,
        kind: kind,
        address: if(kind == :page and Figures.name(assigns.key) != name, do: name),
        row: row,
        run: run,
        places: if(run, do: Reading.places(Enum.map(run.longest, & &1.statement)), else: %{}),
        steps:
          assigns.work.steps
          |> Enum.map(&Map.put(Reading.row(&1.cost, assigns.all), :step, &1.step))
          |> Enum.sort_by(& &1.database, :desc)
      )

    ~H"""
    <.heading trail={trail()} title={Figures.name(@key)}>
      <:facts>
        <span>{Figures.kind(@kind)}<span :if={@address}> · {@address}</span></span>
        <span :if={@row.runs}>{runs(@row.runs)}</span>
        <span :if={@row.queries}>
          {Figures.counted(@row.queries, "query", "queries")} per run
        </span>
        <span>{Figures.time(@row.database)} in the database</span>
        <span>{Figures.share(@row.database, @all)} of all database time</span>
        <span :if={@row.failed > 0} class={Standing.wash(:error)}>
          {Figures.count(@row.failed)} failed · {Figures.moment(@row.failed_at)}
        </span>
      </:facts>
    </.heading>

    <div :if={@row.runs} class="mt-6 grid gap-6 lg:grid-cols-2">
      <.card id="performance-runs" title="Runs" said="By how long they took">
        <.histogram
          id="performance-runs-bars"
          spread={@row.spread}
          marked={@row.typical}
          mark="Typical"
        />
      </.card>
      <.card id="performance-typical" title="A typical run" said={Figures.time(@row.typical)}>
        <.split_list id="performance-typical-parts" parts={@row.parts} />
      </.card>
    </div>

    <.card
      :if={@run}
      id="performance-slowest"
      title="Slowest run"
      said={run_said(@run, @kind)}
      class="mt-6"
    >
      <.waterfall run={@run} places={@places} />
    </.card>

    <.card
      id="performance-asked"
      title="Queries"
      said={Figures.count(@list.found)}
      class={["mt-6", @list.rows != [] && "max-xl:hidden"]}
    >
      <p :if={@list.rows == []} class="px-4 py-3 text-body-sm text-on-surface-muted">None</p>
      <.table :if={@list.rows != []} id="performance-asked-table" rows={@list.rows} inset>
        <:col :let={query} label="Query" key="at" {sorting(@list, "at")}>
          <.query_name id={"performance-asked-#{query.id}"} query={query} />
        </:col>
        <:col :let={query} label="Per run" key="per_run" end {sorting(@list, "per_run")}>
          {per_run(query.per_run)}
        </:col>
        <:col :let={query} label="Repeats" key="repeated" end {sorting(@list, "repeated")}>
          {if query.repeated > 0, do: Figures.count(query.repeated), else: "–"}
        </:col>
        <:col :let={query} label="Average" key="average" end {sorting(@list, "average")}>
          {Figures.time(query.average)}
        </:col>
        <:col :let={query} label="Slowest" key="slowest" end {sorting(@list, "slowest")}>
          {Figures.time(query.slowest)}
        </:col>
        <:col :let={query} label="Rows per run" key="rows" end {sorting(@list, "rows")}>
          {Figures.count(query.rows)}
        </:col>
        <:col :let={query} label="Database time" key="database" end {sorting(@list, "database")}>
          <.share took={query.database} all={query.all} />
        </:col>
      </.table>
      <.shown
        :if={@list.rows != []}
        id="performance-asked-list"
        shown={length(@list.rows)}
        of={@list.found}
        more={more(@list)}
      />
    </.card>

    <section
      :if={@list.rows != []}
      aria-labelledby="performance-asked-narrow-heading"
      class="mt-6 xl:hidden"
    >
      <h2
        id="performance-asked-narrow-heading"
        class="text-body-md font-semibold text-on-surface-strong"
      >
        Queries <span class="font-normal text-on-surface-muted">{Figures.count(@list.found)}</span>
      </h2>
      <.query_list
        id="performance-asked"
        list={@list}
        options={options(:asked)}
        facts={&asked_facts/1}
      />
    </section>

    <.card
      :if={@kind == :page}
      id="performance-steps"
      title="Steps"
      said={Figures.count(length(@steps))}
      class="mt-6"
    >
      <div
        id="performance-steps-scroll"
        tabindex="0"
        role="region"
        aria-labelledby="performance-steps-heading"
        class="overflow-x-auto"
      >
        <.table id="performance-steps-table" rows={@steps} inset>
          <:col :let={step} label="Step">{Figures.step(step.step)}</:col>
          <:col :let={step} label="Runs" end>{Figures.count(step.runs)}</:col>
          <:col :let={step} label="Typical" end>{Figures.time(step.typical)}</:col>
          <:col :let={step} label="Slowest" end>{Figures.time(step.slowest)}</:col>
          <:col :let={step} label="Queries per run" end>{Figures.count(step.queries)}</:col>
          <:col :let={step} label="Database time" sorted={:desc} end>
            {Figures.time(step.database)}
          </:col>
        </.table>
      </div>
    </.card>
    """
  end

  defp run_said(run, kind) do
    [
      Figures.time(run.took),
      if(kind == :page, do: Figures.step(run.step)),
      Figures.moment(run.began_at),
      if(Reading.during_scan?(run), do: "during a library scan")
    ]
    |> Enum.reject(&(&1 == nil))
    |> Enum.join(" · ")
  end

  attr :query, :map, required: true, doc: "from `Reading.query/1`, or nil"
  attr :plan, :any, required: true
  attr :asked_for, :list, required: true
  attr :whole, :map, required: true, doc: "whether the plan and the text are shown in full"

  def query(%{query: nil} = assigns) do
    ~H"""
    <.heading trail={trail()} title="Query">
      <:facts>
        <span id="performance-unrecorded" class={Standing.wash(:warning)}>Not recorded</span>
      </:facts>
    </.heading>
    """
  end

  def query(assigns) do
    lines = Sql.lines(assigns.query.sql)

    assigns =
      assign(assigns,
        lines: if(assigns.whole.sql, do: lines, else: Enum.take(lines, @lines_shown)),
        lines_cut?: length(lines) > @lines_shown
      )

    ~H"""
    <.heading trail={trail()} title={Figures.place(@query.at)}>
      <:facts>
        <span :if={@query.which}>
          {elem(@query.which, 0)} of {elem(@query.which, 1)} on this line
        </span>
        <span>{runs(@query.runs)}</span>
        <span>{Figures.counted(@query.rows, "row", "rows")} per run</span>
        <span>{Figures.time(@query.database)} in the database</span>
        <span>{Figures.share(@query.database, @query.all)} of all database time</span>
        <span :if={@query.failed > 0} class={Standing.wash(:error)}>
          {Figures.count(@query.failed)} failed
        </span>
      </:facts>
    </.heading>

    <div class="mt-6 grid gap-6 lg:grid-cols-2">
      <.card id="performance-runs" title="Runs" said="By how long they took">
        <.histogram
          id="performance-runs-bars"
          spread={@query.spread}
          marked={@query.average}
          mark="Average"
        />
      </.card>
      <.card id="performance-average" title="An average run" said={Figures.time(@query.average)}>
        <.split_list id="performance-average-parts" parts={@query.parts} />
      </.card>
    </div>

    <.card id="performance-plan" title="Plan" said="Estimated cost and rows" class="mt-6">
      <.plan plan={@plan} whole={@whole.plan} />
    </.card>

    <.card
      id="performance-sql"
      title="SQL"
      said={Figures.counted(String.length(@query.sql), "character", "characters")}
      class="mt-6"
    >
      <:actions>
        <span
          id="performance-sql-copied"
          role="status"
          phx-update="ignore"
          class="self-center text-body-sm text-on-surface-muted"
        >
        </span>
        <.button
          id="performance-sql-copy"
          type="button"
          phx-hook="Copy"
          data-copies="performance-sql-text"
          data-says="performance-sql-copied"
        >
          Copy
        </.button>
        <.button
          :if={@lines_cut?}
          id="performance-sql-whole"
          type="button"
          phx-click="whole"
          phx-value-of="sql"
          aria-expanded={to_string(@whole.sql)}
        >
          {if @whole.sql, do: "Show less", else: "Show all"}
        </.button>
      </:actions>
      <textarea id="performance-sql-text" readonly tabindex="-1" aria-hidden="true" class="sr-only">{@query.sql}</textarea>
      <pre
        id="performance-sql-lines"
        dir="ltr"
        class="whitespace-pre-wrap break-words p-4 font-mono text-data text-on-surface-strong"
      ><%= Enum.join(@lines, "\n") %><span :if={@lines_cut? and !@whole.sql}>{"\n…"}</span></pre>
    </.card>

    <.card
      id="performance-asked-for"
      title="Run by"
      said={Figures.count(length(@asked_for))}
      class="mt-6"
    >
      <div
        id="performance-asked-for-scroll"
        tabindex="0"
        role="region"
        aria-labelledby="performance-asked-for-heading"
        class="overflow-x-auto"
      >
        <.table id="performance-asked-for-table" rows={@asked_for} inset>
          <:col :let={asking} label="Name">
            <span class="flex flex-col">
              <.link
                id={"performance-asked-for-#{slug({asking.work, asking.step})}"}
                patch={work_path(asking.work)}
                class="inline-flex min-h-control-height items-center text-body-md text-on-surface-strong hover:underline"
              >
                {asking.name}
              </.link>
              <span class="text-caption text-on-surface-muted">{Figures.step(asking.step)}</span>
            </span>
          </:col>
          <:col :let={asking} label="Runs" end>{Figures.count(asking.runs)}</:col>
          <:col :let={asking} label="Repeats" end>
            {if asking.repeated > 0, do: Figures.count(asking.repeated), else: "–"}
          </:col>
          <:col :let={asking} label="Average" end>{Figures.time(asking.average)}</:col>
          <:col :let={asking} label="Slowest" end>{Figures.time(asking.slowest)}</:col>
          <:col :let={asking} label="Database time" sorted={:desc} end>
            <.share took={asking.database} all={asking.all} />
          </:col>
        </.table>
      </div>
    </.card>
    """
  end

  attr :plan, :any, required: true
  attr :whole, :boolean, required: true

  defp plan(%{plan: :unplanned} = assigns) do
    ~H"""
    <p id="performance-plan-none" class="px-4 py-3 text-body-sm text-on-surface-muted">None</p>
    """
  end

  defp plan(%{plan: {:refused, reason}} = assigns) do
    assigns = assign(assigns, :reason, reason)

    ~H"""
    <p id="performance-plan-refused" class="px-4 py-3 text-body-sm text-on-surface-muted">
      Not planned · {@reason}
    </p>
    """
  end

  defp plan(%{plan: {:ok, [first | _rest] = steps}} = assigns) do
    assigns =
      assign(assigns,
        steps: if(assigns.whole, do: steps, else: Enum.take(steps, @steps_shown)),
        count: length(steps),
        cost: first.cost,
        cut?: length(steps) > @steps_shown
      )

    ~H"""
    <ol id="performance-plan-steps" class="text-body-sm">
      <li
        :for={step <- @steps}
        aria-level={step.depth + 1}
        class={[
          "flex items-center gap-3 px-4 py-2 first:border-t-0",
          "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}
      >
        <span
          class="flex min-w-0 grow flex-wrap items-baseline gap-x-3"
          style={"padding-inline-start: #{min(step.depth, 12) * 0.75}rem"}
        >
          <span class="text-on-surface-strong">{step.does}</span>
          <span :if={step.name} class="break-all font-mono text-caption text-on-surface-muted">
            {step.name}
          </span>
        </span>
        <span class="shrink-0 whitespace-nowrap tabular-nums text-on-surface-muted">
          {Figures.counted(step.rows, "row", "rows")}
        </span>
        <span
          role="img"
          aria-label={"#{Figures.share(step.cost, @cost)} of the cost"}
          title={"#{Figures.share(step.cost, @cost)} of the cost"}
          class="h-1.5 w-16 shrink-0 overflow-hidden rounded-full bg-fill-subtle-strong sm:w-40"
        >
          <span
            class="block h-full min-w-0.5 rounded-full bg-chart-run forced-color-adjust-none"
            style={Figures.width(step.cost, @cost)}
          >
          </span>
        </span>
      </li>
    </ol>
    <div
      :if={@cut?}
      class={[
        "flex items-center justify-between gap-3 px-4 py-2 text-body-sm text-on-surface-muted",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <span class="tabular-nums">{length(@steps)} of {Figures.count(@count)}</span>
      <.button
        id="performance-plan-whole"
        type="button"
        phx-click="whole"
        phx-value-of="plan"
        aria-expanded={to_string(@whole)}
      >
        {if @whole, do: "Show less", else: "Show all"}
      </.button>
    </div>
    """
  end

  defp trail, do: [{"Settings", ~p"/settings"}, {"Performance", ~p"/settings/performance"}]

  defp runs(runs), do: Figures.counted(runs, "run", "runs")

  defp by([]), do: "–"
  defp by([one]), do: one
  defp by([first | rest]), do: "#{first} +#{length(rest)}"

  defp per_run(nil), do: "–"
  defp per_run(count) when count == trunc(count), do: Figures.count(trunc(count))
  defp per_run(count), do: "#{count}"

  defp slug(key), do: :erlang.phash2(key)

  defp options(which), do: for({by, _field, label} <- orders(which), do: {label, by})

  defp shown_by(row, field) when field in [:typical, :slowest, :average, :database],
    do: Figures.time(Map.fetch!(row, field))

  defp shown_by(row, :per_run), do: per_run(row.per_run)
  defp shown_by(row, field) when field in [:name, :at], do: Figures.time(row.database)
  defp shown_by(row, field), do: Figures.count(Map.fetch!(row, field))

  defp sorting(list, by) do
    if list.by == by do
      turned = if list.direction == :desc, do: :asc, else: :desc
      %{sorted: list.direction, sort: address(list, %{by: by, direction: turned})}
    else
      %{sorted: nil, sort: address(list, %{by: by, direction: first_direction(by)})}
    end
  end

  @doc "Which way a list runs when first ordered by a column."
  @spec first_direction(String.t()) :: :asc | :desc
  def first_direction(by) when by in ["name", "at"], do: :asc
  def first_direction(_figure), do: :desc

  defp more(list), do: address(list, %{shown: list.shown + 24})

  @doc "The address of a list as it stands, changed as asked."
  @spec address(map(), map()) :: String.t()
  def address(%{of: nil} = list, changed), do: list |> Map.merge(changed) |> overview_path()

  def address(%{of: key} = list, changed) do
    query = list |> Map.merge(changed) |> Map.delete(:show) |> ordered()
    ~p"/settings/performance/work?#{[{:of, Figures.to_param(key)} | query]}"
  end

  defp overview_path(list), do: ~p"/settings/performance?#{ordered(list)}"

  defp ordered(list) do
    for {name, field} <- [show: :show, find: :find, by: :by, way: :direction, shown: :shown],
        value = list[field],
        value != "",
        do: {name, value}
  end

  defp work_path(key), do: ~p"/settings/performance/work?#{[of: Figures.to_param(key)]}"
end
