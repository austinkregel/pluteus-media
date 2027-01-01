defmodule PluteusWeb.Findings.Kind do
  @moduledoc "One kind of finding: its groups, the files of one of them, and one finding in full."

  use PluteusWeb, :html

  import PluteusWeb.Findings.Parts
  import PluteusWeb.Performance.Charts, only: [card: 1, heading: 1]

  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Ingest.SaidCover
  alias Pluteus.Ingest.UndecidedPicture
  alias Pluteus.LocalTime
  alias PluteusWeb.Choice
  alias PluteusWeb.Clock
  alias PluteusWeb.FindingFacts
  alias PluteusWeb.Findings.Affected
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Words

  @samples 6

  @type act :: :say | :number | :seen | :play_through | :set_aside | :try_again

  @doc "What a person can do about findings of a kind, the first the one most asked for."
  @spec acts(String.t(), [String.t()]) :: [act(), ...]
  def acts(kind, sayable) do
    cond do
      kind == Groups.equated() -> [:seen, :set_aside]
      kind == Groups.numbered_by_name() -> [:number, :set_aside]
      recordings?(kind) -> [:play_through, :set_aside]
      sayable != [] -> [:say, :set_aside, :try_again]
      true -> [:set_aside, :try_again]
    end
  end

  attr :kind, :string, required: true
  attr :groups, :list, required: true
  attr :working, :atom, required: true
  attr :now, DateTime, required: true

  def header(assigns) do
    assigns =
      assign(assigns,
        open: Enum.sum_by(assigns.groups, & &1.count),
        all: if(match?([_, _ | _], assigns.groups), do: all(assigns.kind), else: [])
      )

    ~H"""
    <.heading id="findings-kind" trail={[{"Findings", ~p"/findings"}]} title={Groups.title(@kind)}>
      <:facts>
        <span id="findings-kind-open" class="tabular-nums">
          {if @open > 0, do: "#{Figures.count(@open)} open", else: "None open"}
        </span>
        <span :if={@groups != []} id="findings-kind-found" class="tabular-nums">
          {found_said(@groups, @now)}
        </span>
      </:facts>
      <:actions :if={@all != [] or recordings?(@kind)}>
        <div class="flex max-w-[calc(100vw-2rem)] flex-wrap gap-2">
          <.button :if={recordings?(@kind)} id="kind-recordings" navigate={~p"/findings/recordings"}>
            Damaged recordings
          </.button>
          <.button
            :for={{act, said} <- @all}
            type="button"
            id={"kind-all-#{act}"}
            phx-click="act-on-kind"
            phx-value-act={act}
            disabled={@working != nil}
          >
            {said}
          </.button>
        </div>
      </:actions>
    </.heading>
    """
  end

  defp recordings?(kind), do: Groups.section(kind) == "damaged_recordings"

  defp all(kind) do
    for act <- acts(kind, []) do
      {act,
       case act do
         :number -> "Number all"
         :seen -> "Mark all seen"
         :play_through -> "Play all through again"
         :set_aside -> "Set all aside"
         :try_again -> "Try all again"
       end}
    end
  end

  defp found_said(groups, now) do
    today = day(now)
    first = groups |> Enum.map(& &1.first_at) |> Enum.min(DateTime) |> day()
    last = groups |> Enum.map(& &1.last_at) |> Enum.max(DateTime) |> day()

    if first == last,
      do: "Found #{Clock.day(last, today)}",
      else: "Found #{Clock.day(first, today)} – #{Clock.day(last, today)}"
  end

  defp day(moment), do: moment |> LocalTime.of() |> NaiveDateTime.to_date()

  attr :groups, :list, required: true
  attr :shown, :integer, required: true
  attr :chosen, :string, required: true

  def groups(assigns) do
    assigns = assign(assigns, :open, Enum.sum_by(assigns.groups, & &1.count))

    ~H"""
    <.card id="kind-groups" title="Groups" said={Figures.count(length(@groups))}>
      <.columns class={group_columns()}>
        <span>Group</span>
        <span>Library</span>
        <span class="text-end">Folders</span>
        <span></span>
        <span class="text-end">Open</span>
      </.columns>
      <ul>
        <li
          :for={group <- Enum.take(@groups, @shown)}
          id={"kind-group-#{group.key}"}
          class={[
            linked_row(),
            group_columns(),
            "has-[[aria-current]]:bg-fill-subtle-strong"
          ]}
        >
          <.link
            id={"kind-group-#{group.key}-link"}
            patch={"#{~p"/findings/kinds/#{group.kind}?#{[group: group.key]}"}#kind-group"}
            aria-current={if group.key == @chosen, do: "true"}
            class={[
              "text-on-surface-strong after:absolute after:inset-0 hover:underline",
              "aria-[current]:font-semibold",
              "aria-[current]:before:absolute aria-[current]:before:inset-y-2 aria-[current]:before:start-0",
              "aria-[current]:before:w-[3px] aria-[current]:before:rounded-full aria-[current]:before:bg-accent-solid",
              "aria-[current]:before:forced-color-adjust-none aria-[current]:before:content-['']"
            ]}
          >
            <bdi class="wrap-anywhere">{Groups.name(group)}</bdi>
          </.link>
          <span class="wrap-anywhere text-on-surface-muted max-md:col-start-1 max-md:row-start-2 max-md:text-caption">
            <span :if={match?([_one], group.libraries)} class="md:sr-only">Library </span><bdi>{Groups.library(
              group
            ) || "No library"}</bdi>
          </span>
          <span class="text-end tabular-nums text-on-surface-muted max-md:hidden">
            {Figures.count(group.folders)}<span class="sr-only"> folders</span>
          </span>
          <.part part={group.count} whole={@open} />
          <span class="text-end tabular-nums text-on-surface-strong">
            {Figures.count(group.count)}<span class="sr-only"> open</span>
          </span>
        </li>
      </ul>
      <.more
        id="kind-groups-list"
        shown={min(@shown, length(@groups))}
        of={length(@groups)}
        event="more-groups"
      />
    </.card>
    """
  end

  defp group_columns,
    do:
      "grid-cols-[minmax(0,1fr)_auto] md:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_4.5rem_8rem_4.5rem] lg:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_5rem_12rem_5rem]"

  attr :group, :map, required: true
  attr :listed, :map, required: true
  attr :except, :any, required: true, doc: "the findings left out"
  attr :sayable, :list, required: true
  attr :say, :string, required: true
  attr :working, :atom, required: true
  attr :now, DateTime, required: true

  def group(assigns) do
    %{group: group, listed: listed, except: except} = assigns
    ids = MapSet.new(listed.rows, & &1.finding.id)

    assigns =
      assign(assigns,
        count: group.count - MapSet.size(except),
        unlisted: Enum.reject(except, &(&1 in ids)),
        samples: listed.rows |> Enum.filter(&drawn?(&1.finding)) |> Enum.take(@samples),
        words: listed.rows |> Enum.map(&FindingWords.of(&1.finding)) |> Enum.uniq(),
        acts: acts(group.kind, assigns.sayable)
      )

    ~H"""
    <.card
      id="kind-group"
      title={Groups.name(@group)}
      said={
        [Figures.count(@group.count), Groups.spread(@group)]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" · ")
      }
    >
      <form id="kind-choose" phx-change="choose" phx-submit="choose">
        <input
          :for={id <- @unlisted}
          id={"except-#{id}"}
          type="hidden"
          name="except[]"
          value={id}
        />

        <ul
          :if={@samples != []}
          id="kind-samples"
          class="grid grid-cols-3 gap-4 p-4 md:grid-cols-6"
        >
          <li :for={row <- @samples} class="min-w-0">
            <.link
              id={"sample-#{row.finding.id}"}
              patch={finding_path(row.finding)}
              class="group flex flex-col gap-2"
            >
              <span class="flex aspect-[2/3] items-center justify-center overflow-hidden rounded-sm bg-surface-overlay">
                <img
                  src={~p"/findings/#{row.finding.id}/picture"}
                  alt=""
                  loading="lazy"
                  class="size-full object-contain"
                />
              </span>
              <bdi class="truncate font-mono text-caption text-on-surface-strong group-hover:underline">
                {row.file}
              </bdi>
            </.link>
          </li>
        </ul>

        <dl
          :for={words <- @words}
          class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-1 px-4 py-3 text-body-sm"
        >
          <.said :if={length(@words) > 1} label="Step">{words.step}</.said>
          <.said :if={words.attempted} label="Attempted">{words.attempted}</.said>
          <.said label="What happened">{words.happened}</.said>
          <.said :if={words.remedy} label="What may be done">{words.remedy}</.said>
        </dl>

        <div class={[ruled(), "flex flex-col gap-3 px-4 py-3"]}>
          <.kinds :if={:say in @acts} sayable={@sayable} say={@say} />
          <div class="flex flex-wrap gap-2">
            <.button
              :for={{act, index} <- Enum.with_index(@acts)}
              type="button"
              id={"kind-#{act}"}
              phx-click="act"
              phx-value-act={act}
              variant={if index == 0 and act != :set_aside, do: "solid", else: "subtle"}
              disabled={@count == 0 or @working != nil or (act == :say and @say == nil)}
            >
              {act_said(act, @count, @say)}
            </.button>
          </div>
          <p
            :if={@working}
            id="kind-working"
            class="flex items-center gap-2 text-body-sm text-on-surface-muted"
          >
            <.icon name="hero-arrow-path-micro" class="shrink-0" /> {working_said(@working)}
          </p>
        </div>

        <ul id="kind-files" class={ruled()}>
          <li
            :for={row <- @listed.rows}
            id={"finding-#{row.finding.id}"}
            class={[linked_row(), "grid-cols-[auto_minmax(0,1fr)_auto] ps-1"]}
          >
            <input type="hidden" name="listed[]" value={row.finding.id} />
            <label
              for={"choose-#{row.finding.id}"}
              class="relative z-1 flex size-control-height cursor-pointer items-center justify-center"
            >
              <input
                type="checkbox"
                id={"choose-#{row.finding.id}"}
                name="chosen[]"
                value={row.finding.id}
                checked={row.finding.id not in @except}
                aria-labelledby={"finding-#{row.finding.id}-link"}
                class="size-4 accent-[color:var(--sys-color-fill-solid)] pointer-coarse:size-6"
              />
            </label>
            <.file
              id={"finding-#{row.finding.id}-link"}
              row={row}
              affected={Map.fetch!(@listed.affected, row.finding.id)}
              holdings={@listed.holdings}
              at={row_path(row.finding)}
              within={!joined?(row.finding)}
            />
            <span class="text-end text-caption tabular-nums text-on-surface-muted">
              {note(row.finding, @now)}
            </span>
          </li>
        </ul>
      </form>
      <.more
        id="kind-files-list"
        shown={length(@listed.rows)}
        of={@group.count}
        event="more-files"
      />
    </.card>
    """
  end

  attr :sayable, :list, required: true
  attr :say, :string, required: true

  defp kinds(assigns) do
    ~H"""
    <fieldset class="flex min-w-0 flex-col gap-1">
      <legend class="text-caption text-on-surface-muted">Kind</legend>
      <div class="flex flex-wrap gap-x-4">
        <Choice.choice
          :for={kind <- @sayable}
          id={"say-#{kind}"}
          name="say"
          value={kind}
          checked={kind == @say}
          label={Groups.one(kind)}
        />
      </div>
      <p :if={@say == SaidCover.kind()} id="say-does" class="text-body-sm text-on-surface-muted">
        Each becomes the cover of the item it is named after, or of the only one in its folder.
      </p>
    </fieldset>
    """
  end

  defp act_said(:say, _count, nil), do: "Add"
  defp act_said(:say, count, say), do: "Add #{Groups.counted(say, count)}"

  defp act_said(:number, count, _say),
    do: "Number #{Figures.counted(count, "episode", "episodes")}"

  defp act_said(:seen, count, _say), do: "Mark #{Figures.count(count)} seen"
  defp act_said(:play_through, count, _say), do: "Play #{Figures.count(count)} through again"
  defp act_said(:set_aside, count, _say), do: "Set aside #{Figures.count(count)}"
  defp act_said(:try_again, count, _say), do: "Try #{Figures.count(count)} again"

  defp working_said(:say), do: "Adding"
  defp working_said(:number), do: "Numbering"

  defp finding_path(finding),
    do: ~p"/findings/kinds/#{finding.kind}?#{[finding: finding.id]}"

  defp row_path(%Finding{detail: detail} = finding) do
    if joined?(finding),
      do: ~p"/findings/pairs/#{detail["candidate"]}",
      else: finding_path(finding)
  end

  defp joined?(%Finding{kind: kind, detail: detail}),
    do: kind == Groups.equated() and is_binary(detail["candidate"])

  defp note(%Finding{kind: kind, detail: detail} = finding, now) do
    if kind == Groups.numbered_by_name(),
      do: detail |> episode() |> Words.capitalized(),
      else: Clock.at(finding.recorded_at, now)
  end

  @doc "The season and episode a file name gives."
  @spec episode(map()) :: String.t()
  def episode(%{"season" => 0, "episode" => episode}), do: "special #{episode}"

  def episode(%{"season" => season, "episode" => episode}),
    do: "season #{season}, episode #{episode}"

  defp drawn?(%Finding{kind: kind, detail: %{"format" => format}}) when is_binary(format) do
    kind == Groups.undecided() and UndecidedPicture.drawn?(IngestRegistry.media_type(format))
  end

  defp drawn?(%Finding{}), do: false

  attr :label, :string, required: true
  attr :id, :string, default: nil
  slot :inner_block, required: true

  defp said(assigns) do
    ~H"""
    <dt class="text-on-surface-muted">{@label}</dt>
    <dd id={@id} class="min-w-0 wrap-anywhere text-on-surface-strong">{render_slot(@inner_block)}</dd>
    """
  end

  attr :finding, :map, required: true
  attr :affected, :list, required: true
  attr :holdings, :map, required: true
  attr :sayable, :list, required: true
  attr :say, :string, required: true
  attr :by, :map, required: true, doc: "the name of each person who set it aside or cleared it"
  attr :working, :atom, required: true
  attr :now, DateTime, required: true

  def finding(assigns) do
    %{finding: finding} = assigns

    assigns =
      assign(assigns,
        name: name(finding, assigns.affected, assigns.holdings),
        words: FindingWords.of(finding),
        facts: FindingFacts.facts(finding),
        acts: acts(finding.kind, assigns.sayable),
        state: state(finding)
      )

    ~H"""
    <.heading
      id="finding"
      trail={[
        {"Findings", ~p"/findings"},
        {Groups.title(@finding.kind), ~p"/findings/kinds/#{@finding.kind}"}
      ]}
      title={@name}
    >
      <:facts>
        <span id="finding-state">{state_said(@finding, @state, @by, @now)}</span>
      </:facts>
    </.heading>

    <.card id="finding-card" title={@words.title}>
      <div
        :if={@state == :open and drawn?(@finding)}
        class="flex justify-center bg-surface-overlay p-4"
      >
        <img
          id="finding-picture"
          src={~p"/findings/#{@finding.id}/picture"}
          alt={@name}
          class="max-h-96 max-w-full object-contain"
        />
      </div>
      <dl class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-6 gap-y-2 p-4 text-body-sm">
        <.said label="Step" id="finding-step">{@words.step}</.said>
        <.said :if={@words.attempted} label="Attempted">{@words.attempted}</.said>
        <.said label="What happened">{@words.happened}</.said>
        <.said :for={{label, value} <- @facts} label={label}>
          <span class="whitespace-pre-wrap">{value}</span>
        </.said>
        <.said :if={@affected != []} label="Affects" id="finding-affects">
          <span class="flex flex-col items-start gap-1">
            <Affected.affected
              :for={{affected, index} <- Enum.with_index(@affected)}
              id={"finding-affected-#{index}"}
              affected={affected}
              holdings={@holdings}
            />
          </span>
        </.said>
        <.said label="Found">
          <span class="tabular-nums">{Clock.at(@finding.recorded_at, @now)}</span>
        </.said>
        <.said :if={@words.remedy} label="What may be done">{@words.remedy}</.said>
      </dl>

      <form
        :if={@state == :open}
        id="finding-choose"
        phx-change="choose"
        phx-submit="choose"
        class={[ruled(), "flex flex-col gap-3 px-4 py-3"]}
      >
        <.kinds :if={:say in @acts} sayable={@sayable} say={@say} />
        <div class="flex flex-wrap gap-2">
          <.button
            :for={{act, index} <- Enum.with_index(@acts)}
            type="button"
            id={"finding-#{act}"}
            phx-click="act"
            phx-value-act={act}
            variant={if index == 0 and act != :set_aside, do: "solid", else: "subtle"}
            disabled={@working != nil or (act == :say and @say == nil)}
          >
            {one_said(act, @say)}
          </.button>
          <.button
            :if={joined?(@finding)}
            id="finding-pair"
            navigate={~p"/findings/pairs/#{@finding.detail["candidate"]}"}
          >
            Open the pair
          </.button>
          <.button
            :if={recordings?(@finding.kind)}
            id="finding-recordings"
            navigate={~p"/findings/recordings"}
          >
            Damaged recordings
          </.button>
        </div>
      </form>
      <div :if={@state == :set_aside} class={[ruled(), "px-4 py-3"]}>
        <.button type="button" id="finding-reopen" phx-click="act" phx-value-act="reopen">
          Reopen
        </.button>
      </div>
    </.card>
    """
  end

  defp one_said(:say, nil), do: "Add"
  defp one_said(:say, say), do: "Add as #{say |> Groups.one() |> Words.lowercased()}"
  defp one_said(:number, _say), do: "Number it"
  defp one_said(:seen, _say), do: "Mark seen"
  defp one_said(:play_through, _say), do: "Play through again"
  defp one_said(:set_aside, _say), do: "Set aside"
  defp one_said(:try_again, _say), do: "Try again"

  defp state(%Finding{cleared_at: nil, set_aside_at: nil}), do: :open
  defp state(%Finding{cleared_at: nil}), do: :set_aside
  defp state(%Finding{}), do: :cleared

  defp state_said(_finding, :open, _by, _now), do: "Open"

  defp state_said(finding, :set_aside, by, now),
    do: "Set aside #{Clock.at(finding.set_aside_at, now)} · #{person(by, finding.set_aside_by)}"

  defp state_said(finding, :cleared, by, now),
    do: "Cleared #{Clock.at(finding.cleared_at, now)} · #{person(by, finding.cleared_by)}"

  defp person(by, principal), do: Map.fetch!(by, principal) || "No person"

  defp name(finding, affected, holdings) do
    Enum.find_value(affected, fn
      {:in_library, _root, path} -> Path.basename(path)
      {:arrived, path} -> Path.basename(path)
      _not_a_file -> nil
    end) ||
      case affected do
        [first | _rest] -> Affected.said(first, holdings)
        [] -> Groups.title(finding.kind)
      end
  end
end
