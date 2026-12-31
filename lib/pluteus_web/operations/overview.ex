defmodule PluteusWeb.Operations.Overview do
  @moduledoc "The settings page: what is failing, the library, every pass, the storage services and the configuration."

  use PluteusWeb, :html

  import PluteusWeb.Operations.Parts
  import PluteusWeb.Performance.Charts, only: [card: 1, ground: 0, heading: 1, shown: 1]

  alias Pluteus.LocalTime
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Causes
  alias PluteusWeb.Clock
  alias PluteusWeb.Passes
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Picture
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @to_read [:recorded, :stored]

  @stages %{
    acquire: "Acquire",
    examine: "Examine",
    identify: "Identify",
    place: "Place",
    play: "Play-through",
    normalize: "Normalise",
    analyse: "Analysis",
    purge: "Purge",
    credit: "Credits",
    corpus: "Reference data",
    match: "Matching"
  }

  @groups [
    intake: "Intake",
    analysis: "Analysis",
    matching: "Matching",
    upkeep: "Upkeep",
    reference: "Reference data"
  ]

  @refusals %{
    "size_disagrees" => "Size differs",
    "digest_disagrees" => "Digest differs",
    "schema_sequence_differs" => "Schema changed"
  }

  @ruled "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  attr :now, DateTime, required: true
  attr :jobs, :list, required: true, doc: "from `PluteusWeb.Passes.jobs/2`"
  attr :roots, :list, required: true
  attr :services, :list, required: true
  attr :unread, :map, required: true
  attr :more_unread, :string, required: true, doc: "where more of the files not read are shown"
  attr :reading_hours, :map, required: true
  attr :places, :map, required: true
  attr :ingest, :map, required: true
  attr :corpora, :list, required: true
  attr :sign_in, :map, required: true

  def overview(assigns) do
    grouped = Enum.group_by(assigns.jobs, & &1.group)

    assigns =
      assign(assigns,
        failures: failed(assigns.jobs),
        offset: assigns.reading_hours.utc_offset_minutes,
        grouped: grouped,
        named: Map.new(assigns.jobs, &{&1.name, &1}),
        corpora: Map.new(assigns.corpora, &{corpus_job(&1.corpus), &1}),
        groups: @groups
      )

    ~H"""
    <.heading id="settings" title="Settings">
      <:facts>
        <.health failures={@failures} />
        <span id="settings-running">{running_said(@jobs)}</span>
        <.mounts roots={@roots} />
        <.services_said :for={held <- @services} held={held} now={@now} />
      </:facts>
      <:actions>
        <.button id="settings-performance-link" navigate={~p"/settings/performance"}>
          Performance
        </.button>
      </:actions>
    </.heading>

    <.failures :if={@failures != []} failures={@failures} now={@now} />

    <.library
      roots={@roots}
      ingest={@ingest}
      inbox={@places.inbox}
      services={@services}
      named={@named}
    />

    <div class="flex flex-col gap-4 md:hidden">
      <.fold
        :for={{group, title} <- @groups}
        group={group}
        title={title}
        jobs={Map.fetch!(@grouped, group)}
        corpora={@corpora}
        offset={@offset}
        now={@now}
      />
    </div>

    <div class="grid items-start gap-6 xl:grid-cols-2">
      <div class="flex min-w-0 flex-col gap-6">
        <.group
          :for={group <- [:intake, :upkeep]}
          group={group}
          title={@groups[group]}
          jobs={Map.fetch!(@grouped, group)}
          offset={@offset}
          now={@now}
        />
        <.storage_services
          services={@services}
          root_names={Enum.map(@roots, & &1.name)}
          now={@now}
        />
        <.unread :if={@unread.count > 0} unread={@unread} more={@more_unread} />
      </div>
      <div class="flex min-w-0 flex-col gap-6 max-md:hidden">
        <.group
          group={:analysis}
          title={@groups[:analysis]}
          jobs={Map.fetch!(@grouped, :analysis)}
          offset={@offset}
          now={@now}
        />
        <.matching
          jobs={Map.fetch!(@grouped, :matching)}
          named={@named}
          offset={@offset}
          now={@now}
        />
        <.reference
          jobs={Map.fetch!(@grouped, :reference)}
          corpora={@corpora}
          offset={@offset}
          now={@now}
        />
      </div>
    </div>

    <.configuration
      places={@places}
      roots={@roots}
      reading_hours={@reading_hours}
      sign_in={@sign_in}
    />
    """
  end

  defp corpus_job(corpus), do: Passes.said(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus})

  defp failed(jobs) do
    jobs
    |> Enum.flat_map(fn job ->
      case {failing(job), job.work} do
        {%{} = run, work} ->
          [failure(job, run.ended_at, run.error, work)]

        {nil, %{failed: failed, last_failure: last} = work} when failed > 0 ->
          [failure(job, last.at, last.error, work)]

        {nil, _work} ->
          []
      end
    end)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.sort_by(&(!&1.failing?))
  end

  defp failure(job, at, error, work) do
    %{
      name: job.name,
      slug: job.slug,
      failing?: failing(job) != nil,
      failed: if(work, do: work.failed, else: 0),
      cause: Causes.of(error),
      at: at
    }
  end

  defp failing(%{pass: %{failing?: true, runs: runs}}),
    do: Enum.find(runs, &(&1.outcome == :failed))

  defp failing(_job), do: nil

  attr :failures, :list, required: true

  defp health(assigns) do
    assigns =
      assign(assigns,
        failing: Enum.count(assigns.failures, & &1.failing?),
        failed: Enum.sum_by(assigns.failures, & &1.failed)
      )

    ~H"""
    <span id="settings-health" class="inline-flex items-center gap-2">
      <%= cond do %>
        <% @failing > 0 -> %>
          <.status_dot status={:error} />
          <span class="text-on-surface-strong">
            {Figures.counted(@failing, "pass", "passes")} failing
          </span>
        <% @failed > 0 -> %>
          <.status_dot status={:warning} />
          <span class="text-on-surface-strong">{Figures.count(@failed)} failed this week</span>
        <% true -> %>
          Nothing failing
      <% end %>
    </span>
    """
  end

  defp running_said(jobs) do
    case Enum.sum_by(jobs, &total(&1, :running)) do
      0 -> "Nothing running"
      running -> "#{Figures.count(running)} running"
    end
  end

  attr :roots, :list, required: true

  defp mounts(assigns) do
    assigns = assign(assigns, :away, Enum.count(assigns.roots, &(!&1.mounted?)))

    ~H"""
    <span :if={@roots != []} id="settings-mounts" class="inline-flex items-center gap-2">
      <%= if @away > 0 do %>
        <.status_dot status={:error} />
        <span class="text-on-surface-strong">
          {Figures.counted(@away, "root", "roots")} not mounted
        </span>
      <% else %>
        {length(@roots)} of {Figures.counted(length(@roots), "root", "roots")} mounted
      <% end %>
    </span>
    """
  end

  attr :held, :map, required: true
  attr :now, DateTime, required: true

  defp services_said(assigns) do
    assigns =
      assign(assigns, :well?, well?(assigns.held.standing, assigns.held.service, assigns.now))

    ~H"""
    <span class="inline-flex items-center gap-2">
      <.status_dot :if={!@well?} status={:warning} />
      <span class={!@well? && "text-on-surface-strong"}>
        <bdi>{@held.service.name}</bdi>
        {Words.lowercased(standing_said(@held.standing, @held.service, @now))}
      </span>
    </span>
    """
  end

  attr :failures, :list, required: true
  attr :now, DateTime, required: true

  defp failures(assigns) do
    ~H"""
    <.card id="settings-failures" title="Failures" said={Figures.count(length(@failures))}>
      <ul>
        <li
          :for={failure <- @failures}
          class="border-t-[length:var(--sys-border-width-hairline)] border-border-subtle first:border-t-0"
        >
          <.link
            id={"settings-failure-#{failure.slug}"}
            navigate={~p"/settings/jobs/#{failure.slug}"}
            class={[
              "group grid min-h-control-height items-center gap-x-3 px-4 py-1 text-body-sm hover:bg-fill-subtle-strong",
              "grid-cols-[auto_minmax(0,1fr)_auto_auto]",
              "md:grid-cols-[auto_9.5rem_7rem_minmax(0,1fr)_auto_auto]",
              "lg:grid-cols-[auto_11rem_11rem_minmax(0,1fr)_auto_auto]"
            ]}
          >
            <.status_dot status={if failure.failing?, do: :error, else: :warning} />
            <span class="break-words text-on-surface-strong group-hover:underline">
              {failure.name}
            </span>
            <span class="flex flex-wrap items-center gap-x-2 tabular-nums text-on-surface-strong">
              <span :if={failure.failing?} class={Standing.wash(:error)}>Failing</span>
              <span :if={failure.failed > 0} class="whitespace-nowrap">
                {Figures.count(failure.failed)} this week
              </span>
            </span>
            <span
              title={Causes.said(failure.cause)}
              class="truncate text-on-surface-muted max-md:col-start-2 max-md:row-start-2 max-md:text-caption"
            >
              {Causes.said(failure.cause)}
            </span>
            <span class="whitespace-nowrap text-end tabular-nums text-on-surface-muted max-md:col-start-3 max-md:row-start-2 max-md:text-caption">
              {Clock.at(failure.at, @now)}
            </span>
            <.icon
              name="hero-chevron-right-micro"
              class="text-on-surface-muted max-md:col-start-4 max-md:row-span-2 max-md:row-start-1"
            />
          </.link>
        </li>
      </ul>
    </.card>
    """
  end

  attr :roots, :list, required: true
  attr :ingest, :map, required: true
  attr :inbox, :string, required: true
  attr :services, :list, required: true
  attr :named, :map, required: true

  defp library(assigns) do
    rows = Enum.map(assigns.roots, &root_row/1)
    inbox = inbox_row(assigns.ingest.inbox)

    totals =
      %{
        missing: Enum.sum_by(rows, & &1.missing),
        fingerprinted: Enum.sum_by(rows, & &1.fingerprinted),
        in_roots: Enum.sum_by(rows, & &1.files)
      }
      |> Map.merge(
        Map.new([:to_read, :to_place, :placed, :files], fn figure ->
          {figure, Enum.sum_by([inbox | rows], &Map.fetch!(&1, figure))}
        end)
      )

    assigns =
      assign(assigns,
        rows: rows,
        inbox_row: inbox,
        all: rows ++ [inbox],
        totals: totals,
        findings: assigns.ingest.findings |> Enum.sort_by(&elem(&1, 1), :desc)
      )

    ~H"""
    <.card
      id="settings-library"
      title="Library"
      said={Figures.counted(@totals.files, "file", "files")}
    >
      <:actions>
        <.run_button
          id="library-run-inbox"
          pass={@named["Inbox"].pass}
          label="Run Inbox now"
        >
          Inbox
        </.run_button>
        <.run_button
          :if={@roots != []}
          id="library-run-library-roots"
          pass={@named["Library roots"].pass}
          label="Run Library roots now"
        >
          Library roots
        </.run_button>
      </:actions>
      <p
        :if={@roots == []}
        id="settings-roots-none"
        class="border-b-[length:var(--sys-border-width-hairline)] border-border-subtle px-4 py-3 text-body-sm text-on-surface-muted"
      >
        No library roots · <span class="font-mono text-data">LIBRARY_ROOTS</span>
      </p>
      <div class="grid grid-cols-2 gap-px border-b-[length:var(--sys-border-width-hairline)] border-border-subtle bg-border-subtle lg:grid-cols-4">
        <.stage
          id="settings-to-read"
          label="To read"
          value={@totals.to_read}
          under={most(@all, :to_read)}
        >
          <.run_button
            id="library-run-identify"
            pass={@named["Identify"].pass}
            label="Run Identify now"
          >
            Identify
          </.run_button>
        </.stage>
        <.stage
          id="settings-to-place"
          label="To place"
          value={@totals.to_place}
          under={most(@all, :to_place)}
        >
          <.run_button id="library-run-place" pass={@named["Place"].pass} label="Run Place now">
            Place
          </.run_button>
        </.stage>
        <.stage
          id="settings-placed"
          label="Placed"
          value={@totals.placed}
          under={placed_said(@totals)}
        />
        <.stage
          id="settings-fingerprinted"
          label="Fingerprinted"
          value={@totals.fingerprinted}
          under={fingerprinted_said(@totals, @services)}
        />
      </div>

      <table class="w-full table-fixed text-body-sm text-on-surface-strong max-md:hidden">
        <caption class="sr-only">Library roots and the inbox</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <th scope="col" class="py-2 ps-4 pe-3 text-start font-regular">Root</th>
            <th
              :for={label <- ["To read", "To place", "Placed", "Missing"]}
              scope="col"
              class="w-20 whitespace-nowrap px-3 py-2 text-end font-regular lg:w-24"
            >
              {label}
            </th>
            <th scope="col" class="w-36 py-2 ps-6 pe-4 text-start font-regular lg:w-64">
              Fingerprinted
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"settings-root-#{row.name}"} class="hover:bg-fill-subtle-strong">
            <th
              scope="row"
              class={[ruled(), "h-control-height py-1 ps-4 pe-3 text-start font-regular"]}
            >
              <.root row={row} />
            </th>
            <.figure
              value={row.to_read}
              strong={row.to_read > 0 and row.to_read * 2 > @totals.to_read}
            />
            <.figure value={row.to_place} />
            <.figure value={row.placed} />
            <.figure value={row.missing} />
            <td class={[ruled(), "ps-6 pe-4"]}>
              <span class="flex items-center gap-3">
                <span
                  aria-hidden="true"
                  class="h-1 min-w-0 grow overflow-hidden rounded-full bg-fill-subtle-strong"
                >
                  <span
                    class="block h-full rounded-full bg-chart-other forced-color-adjust-none"
                    style={Figures.width(row.fingerprinted, row.files)}
                  >
                  </span>
                </span>
                <span class="w-10 text-end tabular-nums">
                  {Figures.share(row.fingerprinted, row.files)}
                </span>
              </span>
            </td>
          </tr>
          <tr id="settings-inbox" class="hover:bg-fill-subtle-strong">
            <th
              scope="row"
              class={[ruled(), "h-control-height py-1 ps-4 pe-3 text-start font-regular"]}
            >
              <.root row={Map.put(@inbox_row, :path, @inbox)} />
            </th>
            <.figure value={@inbox_row.to_read} />
            <.figure value={@inbox_row.to_place} />
            <.figure value={@inbox_row.placed} />
            <td class={[ruled(), "px-3 text-end text-on-surface-muted"]}>–</td>
            <td class={[ruled(), "ps-6 pe-4 text-on-surface-muted"]}>–</td>
          </tr>
        </tbody>
      </table>

      <ul class="text-body-sm md:hidden">
        <li
          :for={row <- @all}
          id={"settings-root-#{row.name}-narrow"}
          class="flex flex-col gap-1 border-t-[length:var(--sys-border-width-hairline)] border-border-subtle px-4 py-3 first:border-t-0"
        >
          <span class="flex items-baseline justify-between gap-3">
            <span class="flex min-w-0 flex-wrap items-center gap-x-2 text-on-surface-strong">
              <span class="break-all">{row.name}</span>
              <span :if={!row.mounted?} class={Standing.wash(:error)}>Not mounted</span>
            </span>
            <span class="whitespace-nowrap tabular-nums text-on-surface-strong">
              {Figures.count(row.placed)} placed
            </span>
          </span>
          <span class="flex items-baseline justify-between gap-3 text-caption tabular-nums text-on-surface-muted">
            <span>{outstanding(row)}</span>
            <span :if={row.fingerprinted} class="whitespace-nowrap">
              {Figures.share(row.fingerprinted, row.files)} fingerprinted
            </span>
          </span>
        </li>
      </ul>

      <div
        id="settings-findings"
        class={[ruled(), "flex flex-wrap items-center gap-x-5 px-4 py-1 text-body-sm"]}
      >
        <.link
          id="settings-findings-link"
          navigate={~p"/findings"}
          class="inline-flex min-h-control-height items-center gap-2 font-medium text-on-surface-strong hover:underline"
        >
          Open findings
          <span class="tabular-nums">{Figures.count(Enum.sum_by(@findings, &elem(&1, 1)))}</span>
        </.link>
        <span
          :for={{stage, count} <- @findings}
          id={"settings-findings-#{stage}"}
          class="inline-flex items-center gap-1.5"
        >
          <span class="text-on-surface-muted">{Map.fetch!(stages(), stage)}</span>
          <span class="tabular-nums text-on-surface-strong">{Figures.count(count)}</span>
        </span>
      </div>
    </.card>
    """
  end

  defp stages, do: @stages
  defp ruled, do: @ruled

  defp root_row(root) do
    files = root.states |> Map.values() |> Enum.sum()

    %{
      name: root.name,
      path: root.path,
      mounted?: root.mounted?,
      to_read: count_of(root.states, @to_read),
      to_place: count_of(root.states, [:identified]),
      placed: count_of(root.states, [:placed]),
      missing: root.missing,
      fingerprinted: files - root.not_fingerprinted,
      files: files
    }
  end

  defp inbox_row(states) do
    row = %{
      name: "Inbox",
      mounted?: true,
      to_read: count_of(states, @to_read),
      to_place: count_of(states, [:identified]),
      placed: count_of(states, [:placed]),
      missing: 0,
      fingerprinted: nil
    }

    Map.put(row, :files, row.to_read + row.to_place + row.placed)
  end

  defp count_of(states, which), do: which |> Enum.map(&Map.get(states, &1, 0)) |> Enum.sum()

  defp most(rows, figure) do
    row = Enum.max_by(rows, &Map.fetch!(&1, figure))

    case Map.fetch!(row, figure) do
      0 -> nil
      count -> "#{Figures.count(count)} in #{row.name}"
    end
  end

  defp placed_said(%{missing: 0} = totals), do: Figures.share(totals.placed, totals.files)

  defp placed_said(totals),
    do: "#{Figures.share(totals.placed, totals.files)} · #{Figures.count(totals.missing)} missing"

  defp fingerprinted_said(totals, services) do
    reading =
      for %{service: service, reading: reading} <- services,
          reading > 0,
          do:
            "#{Words.isolated(service.name)} reading #{Figures.counted(reading, "file", "files")}"

    Enum.join([Figures.share(totals.fingerprinted, totals.in_roots) | reading], " · ")
  end

  defp outstanding(row) do
    for(
      {figure, said} <- [to_read: "to read", to_place: "to place", missing: "missing"],
      count = Map.fetch!(row, figure),
      count > 0,
      do: "#{Figures.count(count)} #{said}"
    )
    |> Enum.join(" · ")
  end

  attr :row, :map, required: true

  defp root(assigns) do
    ~H"""
    <span class="flex flex-col items-start gap-x-3 lg:flex-row lg:items-baseline">
      <span class="max-w-full break-words lg:shrink-0">{@row.name}</span>
      <span
        :if={!@row.mounted?}
        id={"settings-root-#{@row.name}-away"}
        class={[Standing.wash(:error), "shrink-0"]}
      >
        Not mounted
      </span>
      <span
        class="max-w-full truncate font-mono text-caption text-on-surface-muted"
        title={@row.path}
      >
        <bdi>{if @row.mounted?, do: @row.path, else: "no .pluteus/mount-check"}</bdi>
      </span>
    </span>
    """
  end

  attr :value, :integer, required: true
  attr :strong, :boolean, default: false

  defp figure(assigns) do
    ~H"""
    <td class={[
      ruled(),
      "whitespace-nowrap px-3 text-end tabular-nums",
      @value == 0 && "text-on-surface-muted",
      @strong && "font-medium"
    ]}>
      {Figures.count(@value)}
    </td>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :under, :string, required: true
  slot :inner_block

  defp stage(assigns) do
    ~H"""
    <div
      id={@id}
      class="flex min-w-0 flex-col gap-x-2 bg-surface-raised px-4 py-3 sm:grid sm:grid-cols-[minmax(0,1fr)_auto] sm:content-start"
    >
      <span class="flex items-center text-body-sm text-on-surface-muted sm:col-start-1 sm:row-start-1 lg:min-h-control-height">
        {@label}
      </span>
      <span class="text-title-md font-semibold tabular-nums text-on-surface-strong sm:col-span-2 sm:row-start-2">
        {Figures.count(@value)}
      </span>
      <span
        :if={@under}
        class="text-caption tabular-nums text-on-surface-muted sm:col-span-2 sm:row-start-3"
      >
        {@under}
      </span>
      <span
        :if={@inner_block != []}
        class="mt-auto pt-2 sm:col-start-2 sm:row-start-1 sm:mt-0 sm:pt-0"
      >
        {render_slot(@inner_block)}
      </span>
    </div>
    """
  end

  attr :group, :atom, required: true
  attr :title, :string, required: true
  attr :jobs, :list, required: true
  attr :offset, :integer, required: true
  attr :now, DateTime, required: true

  defp group(assigns) do
    ~H"""
    <.card
      id={"settings-#{@group}"}
      title={@title}
      said={passes_said(@jobs)}
      class="max-md:hidden"
    >
      <table class="w-full text-body-sm text-on-surface-strong">
        <caption class="sr-only">{@title}</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <.column first>Pass</.column>
            <.column>Runs</.column>
            <.column>Latest 12</.column>
            <.column figures>Last</.column>
            <.column><span class="sr-only">Run now</span></.column>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={job <- shown_jobs(@jobs)}
            id={"settings-job-#{job.slug}"}
            class="hover:bg-fill-subtle-strong"
          >
            <.job_name job={job} />
            <td class={[ruled(), "whitespace-nowrap px-2 text-on-surface-muted"]}>
              {every(job, @offset)}
            </td>
            <td class={[ruled(), "px-2"]}><.ticks runs={runs(job)} /></td>
            <td class={[ruled(), "px-2 text-end tabular-nums"]}><.last job={job} now={@now} /></td>
            <td class={[ruled(), "w-0 pe-2 text-end"]}>
              <.run_mark :if={job.pass} id={"run-#{job.slug}"} pass={job.pass} name={job.name} />
            </td>
          </tr>
        </tbody>
      </table>
    </.card>
    """
  end

  attr :first, :boolean, default: false
  attr :figures, :boolean, default: false
  slot :inner_block, required: true

  defp column(assigns) do
    ~H"""
    <th
      scope="col"
      class={[
        "whitespace-nowrap py-2 font-regular",
        if(@first, do: "ps-4 pe-2", else: "px-2"),
        if(@figures, do: "text-end", else: "text-start")
      ]}
    >
      {render_slot(@inner_block)}
    </th>
    """
  end

  attr :job, :map, required: true
  attr :name, :string, default: nil

  defp job_name(assigns) do
    ~H"""
    <th scope="row" class={[ruled(), "ps-4 pe-2 text-start font-regular"]}>
      <.link
        id={"settings-job-#{@job.slug}-link"}
        navigate={~p"/settings/jobs/#{@job.slug}"}
        class="inline-flex min-h-control-height items-center text-on-surface-strong hover:underline"
      >
        {@name || @job.name}
      </.link>
    </th>
    """
  end

  defp shown_jobs(jobs), do: Enum.filter(jobs, &(&1.pass != nil or activity(&1) != nil))

  defp runs(%{pass: nil}), do: []
  defp runs(%{pass: pass}), do: pass.runs

  defp every(%{pass: nil}, _offset), do: "As needed"
  defp every(%{pass: pass}, offset), do: Clock.every(pass.schedule, offset)

  defp passes_said(jobs),
    do: jobs |> Enum.count(& &1.pass) |> Figures.counted("pass", "passes")

  attr :jobs, :list, required: true
  attr :named, :map, required: true
  attr :offset, :integer, required: true
  attr :now, DateTime, required: true

  defp matching(assigns) do
    said =
      case assigns.jobs |> Enum.map(&every(&1, assigns.offset)) |> Enum.uniq() do
        [every] -> "#{passes_said(assigns.jobs)} · #{Words.lowercased(every)}"
        _several -> passes_said(assigns.jobs)
      end

    kinds =
      for kind <- Passes.matching(),
          do: Map.put(kind, :mark, Surfaces.category_icon(kind.category))

    assigns =
      assign(assigns, said: said, kinds: kinds, steps: Enum.map(hd(kinds).steps, &elem(&1, 0)))

    ~H"""
    <.card id="settings-matching" title="Matching" said={@said}>
      <table class="w-full text-body-sm text-on-surface-strong">
        <caption class="sr-only">Matching</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <.column first>Kind</.column>
            <th
              :for={step <- @steps}
              scope="col"
              class="whitespace-nowrap py-2 pe-12 text-end font-regular"
            >
              {step}
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={kind <- @kinds} class="hover:bg-fill-subtle-strong">
            <th scope="row" class={[ruled(), "ps-4 pe-2 text-start font-regular"]}>
              <span class="flex items-center gap-3">
                <.icon
                  name={kind.mark.glyph <> "-mini"}
                  class={["shrink-0", Picture.hue(kind.mark.class)]}
                />
                {kind.name}
              </span>
            </th>
            <td
              :for={{_step, name} <- kind.steps}
              id={"settings-job-#{@named[name].slug}"}
              class={[ruled(), "whitespace-nowrap pe-2 text-end tabular-nums"]}
            >
              <span class="inline-flex items-center">
                <.link
                  id={"settings-job-#{@named[name].slug}-link"}
                  navigate={~p"/settings/jobs/#{@named[name].slug}"}
                  class="inline-flex min-h-control-height items-center hover:underline"
                >
                  <span class="sr-only">{name},</span>
                  <.last job={@named[name]} now={@now} />
                </.link>
                <.run_mark id={"run-#{@named[name].slug}"} pass={@named[name].pass} name={name} />
              </span>
            </td>
          </tr>
        </tbody>
      </table>
    </.card>
    """
  end

  attr :jobs, :list, required: true
  attr :corpora, :map, required: true
  attr :offset, :integer, required: true
  attr :now, DateTime, required: true

  defp reference(assigns) do
    ~H"""
    <.card id="settings-reference" title="Reference data" said={passes_said(@jobs)}>
      <table class="w-full text-body-sm text-on-surface-strong">
        <caption class="sr-only">Reference data</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <.column first>Corpus</.column>
            <.column>Runs</.column>
            <.column>In use</.column>
            <.column figures>Last</.column>
            <.column><span class="sr-only">Run now</span></.column>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={job <- shown_jobs(@jobs)}
            id={"settings-job-#{job.slug}"}
            class="hover:bg-fill-subtle-strong"
          >
            <.job_name job={job} name={short(job.name)} />
            <td class={[ruled(), "whitespace-nowrap px-2 text-on-surface-muted"]}>
              {every(job, @offset)}
            </td>
            <td class={[ruled(), "px-2"]}>
              <.in_use :if={@corpora[job.name]} corpus={@corpora[job.name]} now={@now} />
            </td>
            <td class={[ruled(), "px-2 text-end tabular-nums"]}><.last job={job} now={@now} /></td>
            <td class={[ruled(), "w-0 pe-2 text-end"]}>
              <.run_mark :if={job.pass} id={"run-#{job.slug}"} pass={job.pass} name={job.name} />
            </td>
          </tr>
        </tbody>
      </table>
    </.card>
    """
  end

  defp short(name), do: name |> String.replace_prefix("Reference data", "") |> unprefixed()

  defp unprefixed(" · " <> corpus), do: corpus
  defp unprefixed(" " <> step), do: Words.capitalized(step)

  attr :corpus, :map, required: true
  attr :now, DateTime, required: true

  defp in_use(assigns) do
    today = assigns.now |> LocalTime.of() |> NaiveDateTime.to_date()
    assigns = assign(assigns, today: today, newest: newest(assigns.corpus, today))

    ~H"""
    <span class="flex flex-col items-start">
      <span :if={@corpus.current} class="whitespace-nowrap">
        {Clock.day(@corpus.current.stated_on, @today)}
      </span>
      <span :if={!@corpus.current} class="whitespace-nowrap text-on-surface-muted">None</span>
      <span :if={@newest} class="flex flex-wrap items-center gap-x-2 pb-1 text-caption">
        <span :if={@newest.refused?} class={Standing.wash(:warning)}>Refused</span>
        <span class="text-on-surface-muted">{@newest.said}</span>
      </span>
    </span>
    """
  end

  defp newest(%{newest: nil}, _today), do: nil

  defp newest(%{newest: %{state: :refused} = snapshot}, today) do
    why = Map.fetch!(@refusals, snapshot.refused_because)
    %{refused?: true, said: "#{Clock.day(snapshot.stated_on, today)} · #{why}"}
  end

  defp newest(%{newest: %{state: :fetching, stated_on: day}}, today),
    do: %{refused?: false, said: "#{Clock.day(day, today)} · Fetching"}

  defp newest(%{newest: %{state: :verified, stated_on: day}}, today),
    do: %{refused?: false, said: "#{Clock.day(day, today)} · Importing"}

  defp newest(%{newest: %{state: :imported}}, _today), do: nil

  attr :group, :atom, required: true
  attr :title, :string, required: true
  attr :jobs, :list, required: true
  attr :corpora, :map, required: true
  attr :offset, :integer, required: true
  attr :now, DateTime, required: true

  defp fold(assigns) do
    assigns = assign(assigns, :failing, Enum.count(assigns.jobs, &failing/1))

    ~H"""
    <details
      id={"settings-#{@group}-fold"}
      open={@failing > 0}
      phx-mounted={JS.ignore_attributes("open")}
      class={[ground(), "group text-body-sm"]}
    >
      <summary
        id={"settings-#{@group}-fold-summary"}
        class="flex min-h-control-height cursor-pointer list-none items-center gap-2 px-4 [&::-webkit-details-marker]:hidden"
      >
        <h2 class="text-body-md font-semibold text-on-surface-strong">{@title}</h2>
        <span class="grow text-on-surface-muted">{passes_said(@jobs)}</span>
        <span :if={@failing > 0} class={Standing.wash(:error)}>{@failing} failing</span>
        <.icon
          name="hero-chevron-down-mini"
          class="shrink-0 text-on-surface-muted group-open:rotate-180"
        />
      </summary>
      <ul>
        <li
          :for={job <- shown_jobs(@jobs)}
          class={[ruled(), "flex items-center gap-3 ps-4 pe-1"]}
        >
          <.link
            id={"settings-job-#{job.slug}-link-narrow"}
            navigate={~p"/settings/jobs/#{job.slug}"}
            class="flex min-h-control-height min-w-0 grow flex-col justify-center py-1"
          >
            <span class="text-on-surface-strong">{job.name}</span>
            <span class="text-caption text-on-surface-muted">{every(job, @offset)}</span>
          </.link>
          <span class="flex shrink-0 flex-col items-end gap-y-0.5 py-1 tabular-nums">
            <.last job={job} now={@now} />
            <.ticks :if={runs(job) != []} runs={runs(job)} />
            <.in_use :if={@corpora[job.name]} corpus={@corpora[job.name]} now={@now} />
          </span>
          <.run_mark :if={job.pass} id={"run-#{job.slug}-narrow"} pass={job.pass} name={job.name} />
          <span :if={!job.pass} class="min-w-control-height shrink-0"></span>
        </li>
      </ul>
    </details>
    """
  end

  attr :services, :list, required: true
  attr :root_names, :list, required: true
  attr :now, DateTime, required: true

  defp storage_services(assigns) do
    ~H"""
    <.card
      id="settings-storage-services"
      title="Storage services"
      said={if @services != [], do: Figures.count(length(@services))}
    >
      <p
        :if={@services == []}
        id="settings-storage-services-none"
        class="px-4 py-3 text-body-sm text-on-surface-muted"
      >
        None connected
      </p>
      <div :if={@services != []}>
        <.storage_service
          :for={held <- @services}
          service={held.service}
          standing={held.standing}
          reading={held.reading}
          root_names={@root_names}
          now={@now}
        />
      </div>
    </.card>
    """
  end

  attr :service, :map, required: true
  attr :standing, :atom, required: true
  attr :reading, :integer, required: true
  attr :root_names, :list, required: true
  attr :now, DateTime, required: true

  defp storage_service(assigns) do
    ~H"""
    <article
      id={"storage-service-#{@service.id}"}
      aria-labelledby={"storage-service-#{@service.id}-name"}
      class="flex flex-wrap items-center gap-x-4 gap-y-3 border-t-[length:var(--sys-border-width-hairline)] border-border-subtle px-4 py-3 text-body-sm first:border-t-0"
    >
      <div class="flex min-w-48 grow basis-0 flex-col gap-1">
        <div class="flex flex-wrap items-center gap-x-2">
          <h3 id={"storage-service-#{@service.id}-name"} class="text-body-sm text-on-surface-strong">
            <bdi>{@service.name}</bdi>
          </h3>
          <span class="font-mono text-caption text-on-surface-muted">
            <bdi>{@service.version}</bdi>
          </span>
          <span
            id={"storage-service-#{@service.id}-standing"}
            class={
              if well?(@standing, @service, @now),
                do: Standing.quiet(),
                else: Standing.wash(:warning)
            }
          >
            {standing_said(@standing, @service, @now)}
          </span>
        </div>
        <p class="tabular-nums text-on-surface-muted">
          {folders_said(@service.roots, @root_names)}<span :if={@standing == :approved}> · reading {Figures.counted(@reading, "file", "files")}</span>
        </p>
        <p
          :if={@service.stopped_at}
          id={"storage-service-#{@service.id}-stopped"}
          class="tabular-nums wrap-anywhere text-on-surface-muted"
        >
          Last stopped {Clock.at(@service.stopped_at, @now)} · <bdi>{@service.stopped_because}</bdi>
        </p>
        <p :if={@standing != :approved} class="text-on-surface-muted">
          Code <span class="font-mono text-data text-on-surface-strong">{@service.code}</span>
        </p>
        <p :if={@standing == :waiting} class="text-on-surface-muted">
          Reads every file in its folders, records their digests and copies their sound here to be analysed.
        </p>
      </div>
      <div :if={@standing == :waiting} class="flex flex-wrap gap-2">
        <.button
          type="button"
          id={"storage-service-#{@service.id}-approve"}
          phx-click="approve-storage-service"
          phx-value-id={@service.id}
          aria-label={"Approve #{Words.isolated(@service.name)}, #{@service.code}"}
          variant="strong"
        >
          Approve
        </.button>
        <.button
          type="button"
          id={"storage-service-#{@service.id}-refuse"}
          phx-click="revoke-storage-service"
          phx-value-id={@service.id}
          aria-label={"Refuse #{Words.isolated(@service.name)}, #{@service.code}"}
        >
          Refuse
        </.button>
      </div>
      <.button
        :if={@standing == :approved}
        type="button"
        id={"storage-service-#{@service.id}-revoke"}
        phx-click="revoke-storage-service"
        phx-value-id={@service.id}
        aria-label={"Revoke #{Words.isolated(@service.name)}"}
      >
        Revoke
      </.button>
    </article>
    """
  end

  defp well?(:approved, service, now), do: StorageServices.connected?(service, now)
  defp well?(standing, _service, _now) when standing in [:waiting, :revoked], do: false

  defp standing_said(:waiting, _service, _now), do: "Waiting for approval"
  defp standing_said(:revoked, _service, _now), do: "Revoked · still asking"

  defp standing_said(:approved, service, now) do
    if StorageServices.connected?(service, now),
      do: "Connected",
      else: "Last seen #{Clock.at(service.last_seen_at, now)}"
  end

  defp folders_said([], _root_names), do: "No folders"

  defp folders_said([_one, _two | _more] = roots, root_names) do
    if Enum.sort(roots) == Enum.sort(root_names),
      do: "All #{length(roots)} roots",
      else: Enum.map_join(roots, ", ", &folder_said(&1, root_names))
  end

  defp folders_said([root], root_names), do: folder_said(root, root_names)

  defp folder_said(root, root_names),
    do: if(root in root_names, do: root, else: "#{root} (not a root)")

  attr :unread, :map, required: true
  attr :more, :string, required: true

  defp unread(assigns) do
    ~H"""
    <.card id="settings-unread" title="Not read or copied" said={Figures.count(@unread.count)}>
      <ul class="text-body-sm">
        <li
          :for={file <- @unread.latest}
          id={"settings-unread-#{file.asset_id}"}
          class="flex flex-wrap items-baseline justify-between gap-x-4 border-t-[length:var(--sys-border-width-hairline)] border-border-subtle px-4 py-2 first:border-t-0"
        >
          <bdi class="min-w-0 break-all font-mono text-data text-on-surface-strong">
            {file_said(file.location)}
          </bdi>
          <span class="min-w-0 wrap-anywhere text-on-surface-muted">{unread_said(file)}</span>
        </li>
      </ul>
      <.shown
        id="settings-unread-list"
        shown={length(@unread.latest)}
        of={@unread.count}
        more={@more}
        class="px-4"
      />
    </.card>
    """
  end

  defp file_said(location) do
    {root, path} = Storage.library_name_and_path!(location)
    "#{root}/#{path}"
  end

  defp unread_said(%{outcome: :changed}), do: "Changed since adoption"
  defp unread_said(%{outcome: :missing}), do: "Missing"
  defp unread_said(%{outcome: :another_file}), do: "Another file"
  defp unread_said(%{outcome: :unreadable, error: error}), do: "Unreadable · #{error}"
  defp unread_said(%{outcome: :another_sound}), do: "Sound · Doesn't match the file"
  defp unread_said(%{outcome: :unsendable, error: error}), do: "Sound · Not copied · #{error}"

  attr :places, :map, required: true
  attr :roots, :list, required: true
  attr :reading_hours, :map, required: true
  attr :sign_in, :map, required: true

  defp configuration(assigns) do
    ~H"""
    <.card id="settings-configuration" title="Configuration">
      <div class="grid gap-x-8 gap-y-3 p-4 text-body-sm md:grid-cols-2 lg:grid-cols-3">
        <dl class={[pairs(), "grid-cols-[8.5rem_minmax(0,1fr)] lg:grid-cols-[7.5rem_minmax(0,1fr)]"]}>
          <.pair label="Primary storage">
            <.code>{@places.storage}</.code>
          </.pair>
          <.pair label="Reference data">
            <.code>{@places.corpora}</.code>
          </.pair>
          <.pair label="Inbox">
            <.code>{@places.inbox}</.code>
          </.pair>
          <.pair label="Held back" id="settings-held-back">
            <span :if={@places.held_back == []}>None</span>
            <span :for={{path, reason} <- @places.held_back} class="block">
              <.code>{path}</.code>
              <span class="text-on-surface-muted">· {held_back(reason)}</span>
            </span>
          </.pair>
        </dl>
        <dl class={[pairs(), "grid-cols-[8.5rem_minmax(0,1fr)] lg:grid-cols-[9.5rem_minmax(0,1fr)]"]}>
          <.pair label="Checked" id="settings-reading-hours">
            {Clock.hours(@reading_hours)}
          </.pair>
          <.pair label="Corruption checks" id="settings-corruption-checks">
            {checks_said(@roots)}
          </.pair>
          <.pair label="Time zone" id="settings-time-zone">
            {utc_offset(@reading_hours.utc_offset_minutes)}
          </.pair>
        </dl>
        <dl class={[pairs(), "grid-cols-[8.5rem_minmax(0,1fr)] lg:grid-cols-[5rem_minmax(0,1fr)]"]}>
          <.pair label="Sign-in">
            <.code>{@sign_in.issuer}</.code>
          </.pair>
          <.pair label="Client">
            <.code :if={@sign_in.client_id}>{@sign_in.client_id}</.code>
            <span class="text-on-surface-muted">
              <span :if={@sign_in.client_id}>·</span> {client_how(@sign_in)}
            </span>
          </.pair>
          <.pair label="Session">{Figures.counted(@sign_in.session_hours, "hour", "hours")}</.pair>
        </dl>
      </div>
    </.card>
    """
  end

  defp pairs, do: "grid content-start gap-x-3 gap-y-2"

  attr :label, :string, required: true
  attr :id, :string, default: nil
  slot :inner_block, required: true

  defp pair(assigns) do
    ~H"""
    <div class="contents">
      <dt class="text-on-surface-muted">{@label}</dt>
      <dd id={@id} class="min-w-0 break-words tabular-nums text-on-surface-strong">
        {render_slot(@inner_block)}
      </dd>
    </div>
    """
  end

  slot :inner_block, required: true

  defp code(assigns) do
    ~H"""
    <bdi class="break-all font-mono text-data">{render_slot(@inner_block)}</bdi>
    """
  end

  defp held_back(:symbolic_link), do: "Symbolic link"
  defp held_back(:ignored), do: "Ignored"
  defp held_back(:not_a_regular_file), do: "Not a regular file"

  defp checks_said(roots) do
    case roots |> Enum.map(& &1.corruption_check_days) |> Enum.uniq() do
      [] ->
        "Off"

      [nil] ->
        "Off"

      [days] ->
        "Every #{days} days"

      _several ->
        Enum.map_join(roots, " · ", &"#{&1.name} every #{&1.corruption_check_days} days")
    end
  end

  defp utc_offset(0), do: "UTC"

  defp utc_offset(minutes) do
    sign = if minutes < 0, do: "−", else: "+"
    "UTC#{sign}" <> Calendar.strftime(Time.add(~T[00:00:00], abs(minutes), :minute), "%H:%M")
  end

  defp client_how(%{how: :given}), do: "Configured"
  defp client_how(%{how: :registered, client_id: nil}), do: "Not registered"
  defp client_how(%{how: :registered}), do: "Registered"
end
