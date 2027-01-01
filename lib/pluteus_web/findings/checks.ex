defmodule PluteusWeb.Findings.Checks do
  @moduledoc "The files a check found damaged and those whose check is overdue, with what may be done."

  use PluteusWeb, :html

  import PluteusWeb.Findings.Parts
  import PluteusWeb.Operations.Parts, only: [status_dot: 1]
  import PluteusWeb.Performance.Charts, only: [card: 1]

  alias Pluteus.Assets
  alias Pluteus.Catalog.Profile
  alias Pluteus.Ingest.Affects
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias PluteusWeb.Clock
  alias PluteusWeb.FindingFacts
  alias PluteusWeb.Findings.Affected
  alias PluteusWeb.Performance.Figures

  @kinds [:mismatched, :rewritten, :unreadable]
  @first 5
  @more 20

  @typedoc "How many files of each kind of damage, and of those overdue, are shown."
  @type shown :: %{String.t() => pos_integer()}

  @doc "The damaged and overdue files, those shown with what they belong to."
  @spec gathered(Profile.t(), shown(), DateTime.t()) :: map()
  def gathered(%Profile{} = profile, shown, now) do
    found = Assets.findings()
    overdue = Assets.overdue(now)
    ids = Enum.map(found ++ overdue, & &1.asset_id)
    checking = Assets.checking(ids)
    unserved = if ids == [], do: MapSet.new(), else: StorageServices.unserved(ids, now)
    by_kind = Enum.group_by(found, &kind/1)

    damaged =
      for kind <- @kinds, files = by_kind[kind] do
        files |> waiting(checking, unserved, limit(shown, kind)) |> Map.put(:kind, kind)
      end

    due =
      overdue
      |> waiting(checking, unserved, limit(shown, :overdue))
      |> Map.put(:days, oldest(overdue, now))

    listed = Enum.flat_map([due | damaged], & &1.files)
    held = listed |> Enum.map(& &1.digital_item_id) |> Enum.uniq() |> Affects.items()

    %{
      checked: Assets.checks().checked,
      damaged: damaged,
      damaged_count: length(found),
      overdue: due,
      held: held,
      holdings: held |> Map.values() |> Enum.map(&List.wrap/1) |> Affected.holdings(profile)
    }
  end

  @doc "What is shown once more of the damaged or overdue files are asked for."
  @spec more(shown(), String.t()) :: shown()
  def more(shown, of), do: Map.update(shown, of, @first + @more, &(&1 + @more))

  defp limit(shown, of), do: Map.get(shown, Atom.to_string(of), @first)

  defp waiting(files, checking, unserved, limit) do
    ids = Enum.map(files, & &1.asset_id)

    %{
      count: length(files),
      files:
        files
        |> Enum.take(limit)
        |> Enum.map(&Map.put(&1, :checking?, MapSet.member?(checking, &1.asset_id))),
      checking: Enum.count(ids, &MapSet.member?(checking, &1)),
      unserved: Enum.count(ids, &MapSet.member?(unserved, &1)),
      to_check: Enum.reject(ids, &MapSet.member?(checking, &1))
    }
  end

  defp oldest([], _now), do: nil

  defp oldest([%{due: due} | _later], now),
    do: Date.diff(DateTime.to_date(now), DateTime.to_date(due))

  defp kind(%{outcome: :mismatched, location: location}),
    do: if(Storage.library?(location), do: :rewritten, else: :mismatched)

  defp kind(%{outcome: :unreadable}), do: :unreadable

  attr :checks, :map, required: true

  def facts(assigns) do
    ~H"""
    <span
      :if={@checks.damaged_count > 0}
      id="findings-damaged"
      class="inline-flex items-center gap-2 text-on-surface-strong"
    >
      <.status_dot status={:error} />
      {Figures.counted(@checks.damaged_count, "file", "files")} damaged
    </span>
    """
  end

  attr :checks, :map, required: true

  def checked(assigns) do
    ~H"""
    <span id="findings-checked">{checked_said(@checks)}</span>
    <span
      :if={@checks.overdue.count > 0}
      id="findings-overdue"
      class="inline-flex items-center gap-2 text-on-surface-strong"
    >
      <.status_dot status={:warning} />
      {Figures.counted(@checks.overdue.count, "check", "checks")} overdue
    </span>
    """
  end

  defp checked_said(%{checked: 0}), do: "No files checked"

  defp checked_said(%{checked: checked, damaged_count: 0}),
    do: "#{Figures.counted(checked, "file", "files")} checked · none changed"

  defp checked_said(%{checked: checked}),
    do: "#{Figures.counted(checked, "file", "files")} checked"

  attr :checks, :map, required: true
  attr :asking, :any, required: true, doc: "which files a check is being asked for"
  attr :now, DateTime, required: true

  def damaged(assigns) do
    ~H"""
    <.card id="damaged" title="Damaged files" said={Figures.count(@checks.damaged_count)}>
      <section
        :for={damage <- @checks.damaged}
        id={"damaged-#{damage.kind}"}
        aria-labelledby={"damaged-#{damage.kind}-title"}
        class="border-t-[length:var(--sys-border-width-hairline)] border-border-subtle first-of-type:border-t-0"
      >
        <div class="flex flex-wrap items-center gap-x-4 gap-y-2 px-4 py-3">
          <div class="flex min-w-0 grow basis-60 flex-col gap-0.5">
            <h3
              id={"damaged-#{damage.kind}-title"}
              class="flex items-center gap-2 text-body-sm font-medium text-on-surface-strong"
            >
              <.status_dot status={:error} /> {title(damage.kind, damage.count)}
            </h3>
            <p
              :if={happened(damage.kind)}
              id={"damaged-#{damage.kind}-happened"}
              class="text-body-sm text-on-surface-muted"
            >
              {happened(damage.kind)}
            </p>
            <p id={"damaged-#{damage.kind}-remedy"} class="text-body-sm text-on-surface-muted">
              {remedy(damage.kind)}
            </p>
            <p
              :if={damage.checking > 0}
              id={"damaged-#{damage.kind}-checking"}
              class="text-body-sm text-on-surface-strong"
            >
              {checking_said(damage)}
            </p>
          </div>
          <.button
            :if={length(damage.to_check) > 1}
            type="button"
            id={"check-again-#{damage.kind}"}
            phx-click="check-again"
            phx-value-kind={damage.kind}
            disabled={@asking != nil}
          >
            Check all {Figures.count(length(damage.to_check))} again
          </.button>
        </div>

        <.columns class={file_columns()}>
          <span>File</span>
          <span>State</span>
          <span class="text-end">Checked</span>
          <span class="text-end">Last sound</span>
          <span></span>
        </.columns>
        <ul class="border-border-subtle max-md:border-t-[length:var(--sys-border-width-hairline)]">
          <li
            :for={file <- damage.files}
            id={"damaged-file-#{file.asset_id}"}
            class={[row(), file_columns()]}
          >
            <.held id={"damaged-file-#{file.asset_id}-name"} file={file} checks={@checks}>
              <dl
                :if={file.reason}
                id={"damaged-file-#{file.asset_id}-reason"}
                class="flex gap-2 text-caption"
              >
                <dt class="shrink-0 text-on-surface-muted">{FindingFacts.label!("error")}</dt>
                <dd class="min-w-0 wrap-anywhere text-on-surface-strong">{file.reason}</dd>
              </dl>
            </.held>
            <span class="text-on-surface-strong">{state(file)}</span>
            <span class="tabular-nums text-on-surface-muted md:text-end">
              <span class="md:sr-only">Checked </span>{Clock.at(file.occurred_at, @now)}
            </span>
            <span class="tabular-nums text-on-surface-muted md:text-end">
              <span class="md:sr-only">Last sound </span>{sound(file.verified_at, @now)}
            </span>
            <span class="md:text-end">
              <.button
                :if={!file.checking?}
                type="button"
                id={"check-again-#{file.asset_id}"}
                phx-click="check-again"
                phx-value-asset={file.asset_id}
                disabled={@asking != nil}
                aria-describedby={"damaged-file-#{file.asset_id}-name"}
              >
                Check again
              </.button>
            </span>
          </li>
        </ul>
        <.more
          id={"damaged-#{damage.kind}"}
          shown={length(damage.files)}
          of={damage.count}
          event="more-files"
          value={damage.kind}
        />
      </section>
    </.card>
    """
  end

  attr :checks, :map, required: true
  attr :asking, :any, required: true
  attr :now, DateTime, required: true

  def overdue(assigns) do
    ~H"""
    <.card id="unverified" title="Checks overdue" said={Figures.count(@checks.overdue.count)}>
      <:actions>
        <.button
          :if={@checks.overdue.to_check != []}
          type="button"
          id="verify-now"
          phx-click="verify-now"
          disabled={@asking != nil}
        >
          Check now
        </.button>
      </:actions>
      <p class="flex flex-wrap gap-x-4 px-4 py-3 text-body-sm text-on-surface-muted">
        <span id="unverified-happened">{overdue_said(@checks.overdue.days)}</span>
        <span
          :if={@checks.overdue.checking > 0}
          id="unverified-checking"
          class="text-on-surface-strong"
        >
          {checking_said(@checks.overdue)}
        </span>
      </p>
      <ul class={ruled()}>
        <li
          :for={file <- @checks.overdue.files}
          id={"unverified-file-#{file.asset_id}"}
          class={[row(), "md:grid-cols-[minmax(0,1fr)_10rem]"]}
        >
          <.held id={"unverified-file-#{file.asset_id}-name"} file={file} checks={@checks} />
          <span class="tabular-nums text-on-surface-muted md:text-end">
            {if file.checking?, do: "Checking", else: "Due #{Clock.at(file.due, @now)}"}
          </span>
        </li>
      </ul>
      <.more
        id="unverified"
        shown={length(@checks.overdue.files)}
        of={@checks.overdue.count}
        event="more-files"
        value="overdue"
      />
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :file, :map, required: true
  attr :checks, :map, required: true
  slot :inner_block

  defp held(assigns) do
    ~H"""
    <div class="flex min-w-0 flex-col items-start">
      <Affected.affected
        id={@id}
        affected={Map.fetch!(@checks.held, @file.digital_item_id)}
        holdings={@checks.holdings}
      />
      <bdi class="break-all font-mono text-caption text-on-surface-muted">
        {Affected.kept(@file.location)}
      </bdi>
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp file_columns,
    do: "md:grid-cols-[minmax(0,1fr)_6rem_7rem_7rem_7.5rem]"

  defp title(:mismatched, 1), do: "Changed since it arrived"
  defp title(:mismatched, _several), do: "Changed since they arrived"
  defp title(:rewritten, _count), do: "Changed in the library's folders"
  defp title(:unreadable, _count), do: "Could not be read"

  defp happened(:rewritten), do: "Size and modification time unchanged"
  defp happened(_kind), do: nil

  defp remedy(:mismatched), do: "Restore from backup"

  defp remedy(:rewritten),
    do: "Give a deliberately rewritten file a new modification time, or restore it from backup"

  defp remedy(:unreadable), do: "Make its storage reachable, or restore it from backup"

  defp state(%{checking?: true}), do: "Checking"
  defp state(%{outcome: :mismatched}), do: "Changed"
  defp state(%{outcome: :unreadable}), do: "Unreadable"

  defp sound(nil, _now), do: "Never"
  defp sound(moment, now), do: Clock.at(moment, now)

  defp overdue_said(0), do: "Oldest due today"
  defp overdue_said(1), do: "Oldest overdue 1 day"
  defp overdue_said(days), do: "Oldest overdue #{Figures.count(days)} days"

  defp checking_said(%{checking: checking, count: count, unserved: 0}),
    do: checking_said(checking, count)

  defp checking_said(%{checking: checking, count: count, unserved: unserved}),
    do:
      "#{checking_said(checking, count)} · #{Figures.count(unserved)} waiting for a storage service"

  defp checking_said(1, 1), do: "Checking"
  defp checking_said(all, all), do: "Checking all #{Figures.count(all)}"
  defp checking_said(some, all), do: "Checking #{Figures.count(some)} of #{Figures.count(all)}"
end
