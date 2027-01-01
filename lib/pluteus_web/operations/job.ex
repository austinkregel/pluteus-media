defmodule PluteusWeb.Operations.Job do
  @moduledoc "One pass and the work it queues: what it failed with, on what, and its latest runs."

  use PluteusWeb, :html

  import PluteusWeb.Operations.Parts

  import PluteusWeb.Performance.Charts,
    only: [axis: 1, card: 1, gridlines: 1, heading: 1, shown: 1]

  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.LocalTime
  alias Pluteus.Matching.Registry
  alias Pluteus.Operations
  alias Pluteus.Operations.Failures
  alias Pluteus.Operations.Subjects
  alias PluteusWeb.Causes
  alias PluteusWeb.Clock
  alias PluteusWeb.Members
  alias PluteusWeb.Passes
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Reading
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @idle %{running: 0, waiting: 0, failed: 0, last_failure: nil}

  @read_at_hours %{"Verification" => "Checked"}

  @ruled "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  @doc "The pass and the queued work an address names, or nil where it names none."
  @spec at(String.t(), DateTime.t()) :: Passes.job() | nil
  def at(slug, now) do
    passes =
      Operations.passes(now, fn worker, args -> Passes.slug(Passes.said(worker, args)) == slug end)

    queued = slug |> Passes.workers_at() |> Enum.reject(&Operations.scheduled?/1)
    held = Operations.queues(now)

    queues =
      for worker <- queued,
          do: Enum.find(held, Map.put(@idle, :worker, worker), &(&1.worker == worker))

    case Passes.jobs(passes, queues) do
      [job] -> job
      [] -> nil
    end
  end

  @doc "What a job's queued work failed with and on this week, or nil where none failed."
  @spec failed(Passes.job(), DateTime.t(), pos_integer(), Profile.t()) :: map() | nil
  def failed(%{work: %{worker: worker, failed: failed}}, now, shown, profile) when failed > 0 do
    [{_day, since} | _later] = days = Operations.week(now)
    latest = Failures.latest(worker, since, shown)
    subjects = Subjects.of(worker, latest)

    %{
      days: Failures.each_day(worker, days),
      errors: worker |> Failures.errors(since) |> by_cause(),
      latest: latest,
      files?: Subjects.files?(worker),
      subjects: subjects,
      holdings: subjects |> Map.values() |> holdings(profile)
    }
  end

  def failed(_job, _now, _shown, _profile), do: nil

  defp by_cause(errors) do
    errors
    |> Enum.group_by(&Causes.of(&1.error))
    |> Enum.map(fn {cause, [commonest | _rarer] = alike} ->
      %{
        cause: cause,
        error: commonest.error,
        count: Enum.sum_by(alike, & &1.count),
        first: alike |> Enum.map(& &1.first) |> Enum.min(DateTime),
        latest: alike |> Enum.map(& &1.latest) |> Enum.max(DateTime)
      }
    end)
    |> Enum.sort_by(& &1.latest, {:desc, DateTime})
    |> Enum.sort_by(& &1.count, :desc)
  end

  defp holdings(subjects, profile) do
    works = subjects |> Enum.map(&work/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    names = Resolution.resolve_many(works, profile)
    categories = Entries.categories_of(works)

    Map.new(works, fn work ->
      {work,
       %{
         name: Map.fetch!(names, work).nomen_string,
         at: Members.path(%{work_id: work, category: categories[work]})
       }}
    end)
  end

  defp work({:file, _path, work}), do: work
  defp work({:image, _profile, work}), do: work
  defp work({:corpus, _corpus, _file}), do: nil
  defp work(subject) when subject in [:gone, :everything], do: nil

  attr :job, :map, required: true
  attr :failed, :map, required: true, doc: "from `failed/4`"
  attr :reading_hours, :map, required: true
  attr :runs_shown, :integer, required: true
  attr :more_runs, :string, required: true
  attr :more_failed, :string, required: true
  attr :now, DateTime, required: true

  def job(assigns) do
    assigns =
      assign(assigns,
        pass: assigns.job.pass,
        work: assigns.job.work,
        streak: streak(assigns.job.pass),
        hours: @read_at_hours[assigns.job.name]
      )

    ~H"""
    <.heading id="settings-job" title={@job.name} trail={[{"Settings", ~p"/settings"}]}>
      <:facts>
        <span :if={@streak != []} class={Standing.wash(:error)}>Failing</span>
        <span
          :if={@failed}
          id="settings-job-failed"
          class={[Standing.wash(:warning), "tabular-nums"]}
        >
          {Figures.count(@work.failed)} failed this week
        </span>
        <span :if={@pass}>{Clock.every(@pass.schedule, @reading_hours.utc_offset_minutes)}</span>
        <span :if={@pass} class="tabular-nums">{next_said(@pass.next_at, @now)}</span>
        <span id="settings-job-activity" class="tabular-nums">{activity(@job) || "Idle"}</span>
        <span :if={@hours} class="tabular-nums">
          {@hours} {Words.lowercased(Clock.hours(@reading_hours))}
        </span>
        <span :if={@pass && @pass.runs != []} id="settings-job-finished" class="tabular-nums">
          {finished_said(@pass.runs)}
        </span>
      </:facts>
      <:actions :if={@pass}>
        <.run_button id="settings-job-run" pass={@pass}>Run now</.run_button>
      </:actions>
    </.heading>

    <.failing :if={@streak != []} pass={@pass} streak={@streak} now={@now} />

    <.failed_work
      :if={@failed}
      failed={@failed}
      count={@work.failed}
      more={@more_failed}
      now={@now}
    />

    <.runs :if={@pass} runs={@pass.runs} shown={@runs_shown} more={@more_runs} now={@now} />

    <.card :if={!@pass && !@failed} id="settings-job-none" title="Failures">
      <p class="px-4 py-3 text-body-sm text-on-surface-muted">None this week</p>
    </.card>
    """
  end

  defp streak(%{failing?: true, runs: runs}) do
    runs |> Enum.reject(&(&1.outcome == :cancelled)) |> Enum.take_while(&(&1.outcome == :failed))
  end

  defp streak(_pass), do: []

  defp next_said(:unknown, _now), do: "Next at start"
  defp next_said(moment, now), do: "Next #{Clock.at(moment, now)}"

  defp finished_said(runs) do
    case Enum.count(runs, &(&1.outcome == :finished)) do
      0 -> "None of the latest #{length(runs)} finished"
      finished -> "#{finished} of the latest #{length(runs)} finished"
    end
  end

  attr :pass, :map, required: true
  attr :streak, :list, required: true
  attr :now, DateTime, required: true

  defp failing(assigns) do
    [latest | _earlier] = assigns.streak

    assigns =
      assign(assigns,
        latest: latest,
        cause: Causes.of(latest.error),
        said: "#{latest_said(length(assigns.streak))} · #{Clock.at(latest.ended_at, assigns.now)}"
      )

    ~H"""
    <.card id="settings-job-error" title={@cause.said} said={@said}>
      <:actions :if={@latest.error}><.copy id="settings-job-error" /></:actions>
      <div class="flex flex-col gap-4 p-4">
        <p :if={@cause.detail} class="break-words text-body-sm text-on-surface-strong">
          {@cause.detail}
        </p>
        <.error_text
          :if={@latest.error}
          id="settings-job-error"
          error={@latest.error}
          label="Error"
        />
        <dl class="flex flex-wrap gap-x-10 gap-y-3 text-body-sm">
          <.fact label="Worker">
            <span class="break-all font-mono text-data">{inspect(@pass.worker)}</span>
          </.fact>
          <.fact label="Queue"><span class="font-mono text-data">{@pass.queue}</span></.fact>
          <.fact label="Schedule">
            <span dir="ltr" class="font-mono text-data">{@pass.schedule}</span> UTC
          </.fact>
          <.fact label="Attempts">{Figures.count(@latest.attempts)}</.fact>
        </dl>
      </div>
    </.card>
    """
  end

  defp latest_said(1), do: "Latest run"
  defp latest_said(runs), do: "Latest #{runs} runs"

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex min-w-0 flex-col">
      <dt class="text-caption text-on-surface-muted">{@label}</dt>
      <dd class="tabular-nums text-on-surface-strong">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :id, :string, required: true

  defp copy(assigns) do
    ~H"""
    <span
      id={"#{@id}-copied"}
      role="status"
      phx-update="ignore"
      class="self-center text-body-sm text-on-surface-muted"
    >
    </span>
    <.button
      id={"#{@id}-copy"}
      type="button"
      phx-hook="Copy"
      data-copies={"#{@id}-copied-text"}
      data-says={"#{@id}-copied"}
    >
      Copy
    </.button>
    """
  end

  attr :id, :string, required: true
  attr :error, :string, required: true
  attr :label, :string, required: true

  defp error_text(assigns) do
    ~H"""
    <textarea
      id={"#{@id}-copied-text"}
      readonly
      tabindex="-1"
      aria-hidden="true"
      class="sr-only"
    >{@error}</textarea>
    <pre
      id={"#{@id}-text"}
      dir="ltr"
      tabindex="0"
      role="region"
      aria-label={@label}
      class="max-h-80 overflow-auto whitespace-pre-wrap break-words rounded-md bg-surface-base p-4 font-mono text-data text-on-surface-strong"
    ><%= @error %></pre>
    """
  end

  attr :failed, :map, required: true
  attr :count, :integer, required: true
  attr :more, :string, required: true
  attr :now, DateTime, required: true

  defp failed_work(assigns) do
    [latest | _earlier] = assigns.failed.latest

    assigns =
      assign(assigns,
        latest: latest,
        latest_said:
          Enum.join(
            [
              Causes.of(latest.error).said,
              Clock.at(latest.at, assigns.now),
              "attempt #{latest.attempt} of #{latest.max_attempts}"
            ],
            " · "
          )
      )

    ~H"""
    <.each_day days={@failed.days} now={@now} />
    <.errors errors={@failed.errors} count={@count} now={@now} />
    <.card id="settings-job-latest" title="Latest failure" said={@latest_said}>
      <:actions :if={@latest.error}><.copy id="settings-job-latest" /></:actions>
      <div :if={@latest.error} class="p-4">
        <.error_text id="settings-job-latest" error={@latest.error} label="Error" />
      </div>
    </.card>
    <.subjects failed={@failed} count={@count} more={@more} now={@now} />
    """
  end

  attr :days, :list, required: true
  attr :now, DateTime, required: true

  defp each_day(assigns) do
    today = assigns.now |> LocalTime.of() |> NaiveDateTime.to_date()

    assigns =
      assign(assigns,
        axis: assigns.days |> Enum.map(& &1.failed) |> Enum.max() |> Reading.counts_axis(),
        days: Enum.map(assigns.days, &Map.put(&1, :said, Clock.day(&1.date, today))),
        said:
          "#{Figures.count(Enum.sum_by(assigns.days, & &1.failed))} this week · " <>
            "#{Figures.count(Enum.sum_by(assigns.days, & &1.finished))} finished"
      )

    ~H"""
    <.card id="settings-job-days" title="Failed each day" said={@said}>
      <div dir="ltr" class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-2 p-4 pt-8">
        <.axis marks={@axis.marks} said={&Figures.count/1} />
        <div class="relative h-28">
          <.gridlines marks={@axis.marks} />
          <ol id="settings-job-days-bars" class="absolute inset-0 flex">
            <li
              :for={day <- @days}
              title={day_said(day)}
              class="flex h-full min-w-0 grow basis-0 flex-col items-center justify-end hover:bg-fill-subtle-strong"
            >
              <span class="sr-only">{day_said(day)}</span>
              <span
                aria-hidden="true"
                class={[
                  "text-caption tabular-nums",
                  if(day.failed == 0, do: "text-on-surface-muted", else: "text-on-surface-strong")
                ]}
              >
                {Figures.count(day.failed)}
              </span>
              <span
                :if={day.failed > 0}
                aria-hidden="true"
                class="block min-h-0.5 w-1/2 max-w-[2rem] shrink-0 rounded-t-sm bg-status-error forced-color-adjust-none"
                style={"height: #{Float.round(day.failed / @axis.top * 100, 2)}%"}
              >
              </span>
            </li>
          </ol>
        </div>
        <span></span>
        <div
          aria-hidden="true"
          class="mt-2 flex text-center text-caption tabular-nums text-on-surface-muted"
        >
          <span :for={day <- @days} class="min-w-0 grow basis-0">
            <span class="block">{day.said}</span>
            <span class="block max-md:hidden">{Figures.count(day.finished)} finished</span>
          </span>
        </div>
      </div>
    </.card>
    """
  end

  defp day_said(day),
    do:
      "#{day.said} · #{Figures.count(day.failed)} failed · #{Figures.count(day.finished)} finished"

  attr :errors, :list, required: true
  attr :count, :integer, required: true
  attr :now, DateTime, required: true

  defp errors(assigns) do
    ~H"""
    <.card id="settings-job-errors" title="Errors" said={Figures.count(length(@errors))}>
      <table class="w-full table-fixed text-body-sm text-on-surface-strong">
        <caption class="sr-only">Errors</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <.column class="ps-4">Error</.column>
            <.column figures class="w-20 max-md:pe-4 lg:w-56">Failed</.column>
            <.column figures class="w-32 max-md:hidden">First</.column>
            <.column figures class="w-36 pe-4 max-md:hidden">Latest</.column>
          </tr>
        </thead>
        <tbody>
          <tr :for={{error, index} <- Enum.with_index(@errors)} id={"settings-job-errors-#{index}"}>
            <td class={[ruled(), "py-2 ps-4 pe-2"]}>
              <span class="block break-words">
                {if error.error, do: Causes.said(error.cause), else: "Not recorded"}
              </span>
              <span
                :if={error.error not in [nil, error.cause.said]}
                dir="ltr"
                class="block break-words font-mono text-data text-on-surface-muted"
              >
                {error.error}
              </span>
              <span class="flex flex-wrap gap-x-4 text-caption tabular-nums text-on-surface-muted md:hidden">
                <span class="whitespace-nowrap">First {Clock.at(error.first, @now)}</span>
                <span class="whitespace-nowrap">Latest {Clock.at(error.latest, @now)}</span>
              </span>
            </td>
            <td class={[ruled(), "px-2 max-md:pe-4"]}>
              <span class="flex items-center justify-end gap-4">
                <span
                  aria-hidden="true"
                  class="h-1 min-w-0 grow overflow-hidden rounded-full bg-fill-subtle-strong max-lg:hidden"
                >
                  <span
                    class="block h-full min-w-0.5 rounded-full bg-chart-other forced-color-adjust-none"
                    style={Figures.width(error.count, @count)}
                  >
                  </span>
                </span>
                <span class="tabular-nums">{Figures.count(error.count)}</span>
              </span>
            </td>
            <td class={[
              ruled(),
              "whitespace-nowrap px-2 text-end tabular-nums text-on-surface-muted max-md:hidden"
            ]}>
              {Clock.at(error.first, @now)}
            </td>
            <td class={[
              ruled(),
              "whitespace-nowrap ps-2 pe-4 text-end tabular-nums text-on-surface-muted max-md:hidden"
            ]}>
              {Clock.at(error.latest, @now)}
            </td>
          </tr>
        </tbody>
      </table>
    </.card>
    """
  end

  defp ruled, do: @ruled

  defp error_said(nil), do: "Not recorded"
  defp error_said(error), do: Causes.of(error).said

  attr :class, :any, default: nil
  attr :figures, :boolean, default: false
  slot :inner_block, required: true

  defp column(assigns) do
    ~H"""
    <th
      scope="col"
      class={[
        "whitespace-nowrap px-2 py-2 font-regular",
        if(@figures, do: "text-end", else: "text-start"),
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </th>
    """
  end

  attr :failed, :map, required: true
  attr :count, :integer, required: true
  attr :more, :string, required: true
  attr :now, DateTime, required: true

  defp subjects(assigns) do
    assigns =
      assign(assigns,
        title: if(assigns.failed.files?, do: "Files", else: "Failures"),
        of: of_what(assigns.failed)
      )

    ~H"""
    <.card id="settings-job-files" title={@title} said={Figures.count(@count)}>
      <table class="w-full table-fixed text-body-sm text-on-surface-strong">
        <caption class="sr-only">{@title}</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <.column :if={@of} class="ps-4">{@of}</.column>
            <.column class={if @of, do: "w-1/3 max-md:hidden", else: "ps-4"}>Error</.column>
            <.column figures class="w-28 pe-4 md:w-36">Failed</.column>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={failure <- @failed.latest}
            id={"settings-job-failure-#{failure.id}"}
            class="hover:bg-fill-subtle-strong"
          >
            <td :if={@of} class={[ruled(), "h-control-height py-1 ps-4 pe-2"]}>
              <.subject
                id={"settings-job-failure-#{failure.id}-holding"}
                subject={Map.fetch!(@failed.subjects, failure.id)}
                holdings={@failed.holdings}
              />
              <span class="block break-words text-caption text-on-surface-muted md:hidden">
                {Causes.of(failure.error).said}
              </span>
            </td>
            <td
              title={failure.error}
              class={[
                ruled(),
                "h-control-height truncate px-2 text-on-surface-muted",
                if(@of, do: "max-md:hidden", else: "ps-4")
              ]}
            >
              {error_said(failure.error)}
            </td>
            <td class={[
              ruled(),
              "whitespace-nowrap ps-2 pe-4 text-end tabular-nums text-on-surface-muted"
            ]}>
              {Clock.at(failure.at, @now)}
            </td>
          </tr>
        </tbody>
      </table>
      <.shown
        id="settings-job-files"
        shown={length(@failed.latest)}
        of={@count}
        more={@more}
        class="px-4"
      />
    </.card>
    """
  end

  defp of_what(%{files?: true}), do: "File"

  defp of_what(%{subjects: subjects}) do
    case Map.values(subjects) do
      [:everything | _all] -> nil
      [{:corpus, _corpus, _file} | _all] -> "Corpus"
      _images -> "Holding"
    end
  end

  attr :id, :string, required: true
  attr :subject, :any, required: true
  attr :holdings, :map, required: true

  defp subject(%{subject: {:file, path, work}} = assigns) do
    assigns =
      assign(assigns,
        name: Path.basename(path),
        under: Path.dirname(path),
        path: path,
        at: work && Map.fetch!(assigns.holdings, work).at
      )

    ~H"""
    <.named id={@id} at={@at} name={@name} under={@under} title={@path} />
    """
  end

  defp subject(%{subject: {:image, image, work}} = assigns) do
    holding = Map.fetch!(assigns.holdings, work)
    assigns = assign(assigns, name: holding.name, at: holding.at, under: image)

    ~H"""
    <.named id={@id} at={@at} name={@name} under={@under} title={@name} />
    """
  end

  defp subject(%{subject: {:corpus, corpus, file}} = assigns) do
    assigns = assign(assigns, name: Registry.name!(corpus), under: file)

    ~H"""
    <.named id={@id} name={@name} under={@under} title={@under || @name} />
    """
  end

  defp subject(%{subject: :gone} = assigns) do
    ~H"""
    <span class="text-on-surface-muted">No longer held</span>
    """
  end

  attr :id, :string, required: true
  attr :at, :string, default: nil
  attr :name, :string, required: true
  attr :under, :string, required: true
  attr :title, :string, required: true

  defp named(assigns) do
    ~H"""
    <span title={@title} class="flex min-w-0 items-center gap-x-3 max-md:flex-col max-md:items-start">
      <.link
        :if={@at}
        id={@id}
        navigate={@at}
        class="flex min-h-control-height min-w-0 max-w-full items-center hover:underline md:max-w-[70%] md:shrink-0"
      >
        <bdi class="break-all md:truncate">{@name}</bdi>
      </.link>
      <bdi :if={!@at} class="min-w-0 max-w-full break-all md:max-w-[70%] md:shrink-0 md:truncate">
        {@name}
      </bdi>
      <bdi
        :if={@under}
        class="min-w-0 max-w-full truncate font-mono text-caption text-on-surface-muted"
      >
        {@under}
      </bdi>
    </span>
    """
  end

  attr :runs, :list, required: true
  attr :shown, :integer, required: true
  attr :more, :string, required: true
  attr :now, DateTime, required: true

  defp runs(%{runs: []} = assigns) do
    ~H"""
    <.card id="settings-job-runs" title="Runs">
      <p class="px-4 py-3 text-body-sm text-on-surface-muted">None this week</p>
    </.card>
    """
  end

  defp runs(assigns) do
    runs = Enum.map(assigns.runs, &Map.put(&1, :took, took(&1)))
    longest = runs |> Enum.map(&(&1.took || 0)) |> Enum.max()

    assigns =
      assign(assigns,
        runs: runs,
        drawn: Enum.reverse(runs),
        axis: Reading.times_axis(longest),
        outcomes: runs |> Enum.map(& &1.outcome) |> Enum.uniq() |> Enum.sort()
      )

    ~H"""
    <.card
      id="settings-job-runs"
      title="Runs"
      said={"Latest #{length(@runs)} · time taken"}
    >
      <:actions>
        <ul class="flex flex-wrap gap-x-4 text-body-sm text-on-surface-muted">
          <li :for={outcome <- @outcomes} class="flex items-center gap-2">
            <span aria-hidden="true" class="flex w-2.5 justify-center">
              <span class={["block h-3 rounded-t-sm", mark(outcome), swatch(outcome)]}></span>
            </span>
            {outcome_said(outcome)}
          </li>
        </ul>
      </:actions>
      <div dir="ltr" class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-2 p-4 pt-6">
        <.axis marks={@axis.marks} said={&Figures.tick/1} />
        <div class="relative h-24">
          <.gridlines marks={@axis.marks} />
          <ol id="settings-job-runs-bars" class="absolute inset-0 flex">
            <li
              :for={run <- @drawn}
              title={run_said(run, @now)}
              class="flex h-full min-w-0 grow basis-0 items-end justify-center hover:bg-fill-subtle-strong"
            >
              <span class="sr-only">{run_said(run, @now)}</span>
              <span
                :if={run.took}
                aria-hidden="true"
                class={["block min-h-0.5 rounded-t-sm", mark(run.outcome), bar(run.outcome)]}
                style={"height: #{Float.round(run.took / @axis.top * 100, 2)}%"}
              >
              </span>
            </li>
          </ol>
        </div>
        <span></span>
        <div
          aria-hidden="true"
          class="mt-1 flex justify-between text-caption tabular-nums text-on-surface-muted"
        >
          <span>{Clock.at(hd(@drawn).ended_at, @now)}</span>
          <span :if={length(@drawn) > 1}>{Clock.at(hd(@runs).ended_at, @now)}</span>
        </div>
      </div>
      <table class="w-full table-fixed text-body-sm text-on-surface-strong">
        <caption class="sr-only">Runs</caption>
        <thead class="text-caption text-on-surface-muted">
          <tr class={ruled()}>
            <.column class="w-28 ps-4 md:w-40">Started</.column>
            <.column figures class="w-20 md:w-28">Took</.column>
            <.column class="max-md:ps-3 max-md:pe-1 md:w-56 md:ps-6">Ended</.column>
            <.column class="pe-4 max-md:hidden">Error</.column>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={run <- Enum.take(@runs, @shown)}
            id={"settings-job-run-#{run.id}"}
            class="hover:bg-fill-subtle-strong"
          >
            <td class={[ruled(), "h-control-height whitespace-nowrap ps-4 pe-2 tabular-nums"]}>
              {if run.began_at, do: Clock.at(run.began_at, @now), else: "–"}
            </td>
            <td class={[ruled(), "whitespace-nowrap px-2 text-end tabular-nums"]}>
              {Figures.time(run.took)}
            </td>
            <td class={[ruled(), "py-1 ps-3 pe-1 md:ps-6 md:pe-2"]}>
              <span class="flex items-center gap-2">
                <.status_dot :if={run.outcome == :failed} status={:error} />
                {ended_said(run)}
              </span>
              <span
                :if={run.outcome == :failed}
                class="block break-words text-caption text-on-surface-muted md:hidden"
              >
                {Causes.of(run.error).said}
              </span>
            </td>
            <td
              title={run.error}
              class={[ruled(), "truncate ps-2 pe-4 text-on-surface-muted max-md:hidden"]}
            >
              {if run.outcome == :failed, do: error_said(run.error), else: "None"}
            </td>
          </tr>
        </tbody>
      </table>
      <.shown
        id="settings-job-runs-list"
        shown={min(@shown, length(@runs))}
        of={length(@runs)}
        more={@more}
        class="px-4"
      />
    </.card>
    """
  end

  defp took(%{began_at: nil}), do: nil
  defp took(run), do: max(DateTime.diff(run.ended_at, run.began_at, :microsecond), 0)

  defp mark(:finished), do: "bg-chart-other forced-color-adjust-none"
  defp mark(:failed), do: "bg-status-error forced-color-adjust-none"

  defp mark(:cancelled),
    do: "border-[length:var(--sys-border-width-component)] border-border-strong"

  defp bar(:finished), do: "w-1/3 max-w-[0.375rem]"
  defp bar(outcome) when outcome in [:failed, :cancelled], do: "w-3/4 max-w-[1rem]"

  defp swatch(:finished), do: "w-1"
  defp swatch(outcome) when outcome in [:failed, :cancelled], do: "w-2.5"

  defp outcome_said(:finished), do: "Finished"
  defp outcome_said(:failed), do: "Failed"
  defp outcome_said(:cancelled), do: "Cancelled"

  defp run_said(run, now),
    do: "#{Clock.at(run.ended_at, now)} · #{Figures.time(run.took)} · #{ended_said(run)}"

  defp ended_said(%{outcome: :failed, state: state}) when state in ["discarded", "cancelled"],
    do: "Failed"

  defp ended_said(%{outcome: :failed, state: "retryable"}), do: "Failed · retrying"

  defp ended_said(%{outcome: :failed, state: state}) when state in ["available", "scheduled"],
    do: "Failed · waiting to retry"

  defp ended_said(%{outcome: :failed, state: "suspended"}), do: "Failed · suspended"

  defp ended_said(%{outcome: outcome}) when outcome in [:finished, :cancelled],
    do: outcome_said(outcome)
end
