defmodule PluteusWeb.FindingsLive do
  @moduledoc "The findings, undecided pairs and equations surface."

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Affects
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias PluteusWeb.Chrome
  alias PluteusWeb.Deciding
  alias PluteusWeb.FindingFacts
  alias PluteusWeb.Interface
  alias PluteusWeb.Members
  alias PluteusWeb.Pairs
  alias PluteusWeb.Words

  @numbered_by_name "numbered_only_by_file_name"

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket), do: :ok = Assets.subscribe_checked()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:announcement, "")
     |> assign(:deciding, %{})
     |> assign(:decided, nil)
     |> gathered()}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"pair" => id}, _uri, socket) do
    card = card!(socket, id)

    {:noreply,
     update(socket, :deciding, &Map.put(&1, id, Deciding.open(card, socket.assigns.principal_id)))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl Phoenix.LiveView
  def handle_info({:checked, _asset}, socket), do: {:noreply, gathered(socket)}

  @impl Phoenix.LiveView
  def handle_event("clear", %{"id" => id}, socket) do
    {:ok, _finding} = Ingest.clear_finding(id, socket.assigns.principal_id)

    {:noreply, socket |> gathered() |> assign(:announcement, "Cleared")}
  end

  def handle_event("clear-group", %{"key" => key}, socket) do
    group =
      Enum.find(socket.assigns.groups, &(&1.key == key)) ||
        raise ArgumentError, "#{key} is not a group of findings this surface shows"

    principal = socket.assigns.principal_id

    {:ok, _cleared} =
      Repo.transaction(fn ->
        for finding <- group.findings do
          {:ok, cleared} = Ingest.clear_finding(finding.id, principal)
          cleared
        end
      end)

    said = "Cleared #{group.count}"

    {:noreply, socket |> gathered() |> assign(:announcement, said)}
  end

  def handle_event("number-from-name", %{"id" => id}, socket) do
    finding = numbered_by_name!(socket, id)
    holding = numbered_holding(socket, finding)
    place = episode_named(finding.detail)

    case Place.number_from_file_name(finding.id, socket.assigns.principal_id) do
      {:ok, _position} ->
        notice = %{
          said: "Numbered #{Words.isolated(holding.name)} · #{place}",
          at: holding.at,
          opened: "Open the episode"
        }

        {:noreply, socket |> gathered() |> assign(decided: notice, announcement: notice.said)}

      {:error, :position_taken} ->
        said = "#{Words.isolated(holding.name)} not numbered · another episode holds #{place}"

        {:noreply, socket |> gathered() |> put_flash(:error, said) |> assign(:announcement, said)}
    end
  end

  def handle_event("number-group-from-names", %{"key" => key}, socket) do
    group =
      Enum.find(socket.assigns.groups, &(&1.key == key and numbered_by_name?(&1.kind))) ||
        raise ArgumentError, "#{key} is not a group of episodes numbered by their file names"

    principal = socket.assigns.principal_id

    outcomes =
      Enum.group_by(group.findings, fn finding ->
        case Place.number_from_file_name(finding.id, principal) do
          {:ok, _position} -> :numbered
          {:error, :position_taken} -> :taken
        end
      end)

    numbered = length(Map.get(outcomes, :numbered, []))
    taken = length(Map.get(outcomes, :taken, []))

    {:noreply, socket |> gathered() |> numbered_shown(numbered, taken)}
  end

  def handle_event("verify-now", _params, %{assigns: %{unverified: %{to_check: []}}}),
    do: raise(ArgumentError, "every file this surface names is being checked already")

  def handle_event("verify-now", _params, socket) do
    ids = socket.assigns.unverified.to_check
    :ok = Assets.check_now(ids)

    said = "Checking #{length(ids)} #{files(length(ids))}"

    {:noreply, socket |> gathered() |> assign(:announcement, said)}
  end

  def handle_event("check-again", %{"kind" => kind}, socket) do
    damage =
      Enum.find(socket.assigns.damaged, &(Atom.to_string(&1.kind) == kind)) ||
        raise ArgumentError, "#{kind} is not damage this surface shows"

    case damage.to_check do
      [] ->
        raise ArgumentError, "every #{kind} file this surface names is being checked already"

      ids ->
        :ok = Assets.check_now(ids)
        said = "Checking #{length(ids)} #{files(length(ids))} again"

        {:noreply, socket |> gathered() |> assign(:announcement, said)}
    end
  end

  def handle_event("seen", %{"id" => id}, socket) do
    %{finding: finding} = equation!(socket, id)
    {:ok, _cleared} = Ingest.clear_finding(finding.id, socket.assigns.principal_id)

    {:noreply, socket |> gathered() |> assign(:announcement, "Cleared")}
  end

  def handle_event("decide-how", %{"id" => id}, socket) do
    card = card!(socket, id)
    principal = socket.assigns.principal_id

    {:noreply,
     update(socket, :deciding, fn deciding ->
       if Map.has_key?(deciding, id),
         do: Map.delete(deciding, id),
         else: Map.put(deciding, id, Deciding.open(card, principal))
     end)}
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    _shown = card!(socket, id)

    {:noreply, update(socket, :deciding, &Map.delete(&1, id))}
  end

  def handle_event("deciding", %{"pair" => id} = params, socket) do
    card = card!(socket, id)
    principal = socket.assigns.principal_id

    {:noreply,
     update(socket, :deciding, fn deciding ->
       Map.update!(deciding, id, &Deciding.changed(&1, card, params, principal))
     end)}
  end

  def handle_event("decide", %{"pair" => id} = params, socket) do
    card = card!(socket, id)
    principal = socket.assigns.principal_id
    equation = Enum.find(socket.assigns.equations, &(&1.card.id == id))

    cleared = fn ->
      if equation, do: {:ok, _} = Ingest.clear_finding(equation.finding.id, principal)
    end

    card |> Deciding.decide(params, principal, cleared) |> decided(socket, id)
  end

  def handle_event("not-the-same", %{"id" => id}, socket) do
    socket |> card!(id) |> Deciding.distinct(socket.assigns.principal_id) |> decided(socket, id)
  end

  defp decided({:ok, notice}, socket, id) do
    {:noreply,
     socket
     |> update(:deciding, &Map.delete(&1, id))
     |> gathered()
     |> assign(decided: notice, announcement: notice.said)}
  end

  defp decided({:error, :decided_meanwhile}, socket, _id) do
    {:noreply,
     socket
     |> gathered()
     |> put_flash(:error, "Already decided by someone else")}
  end

  defp decided({:error, {:stands, said}}, socket, _id),
    do: {:noreply, put_flash(socket, :error, said)}

  defp card!(socket, id) do
    Enum.find(socket.assigns.pairs, &(&1.id == id)) ||
      Enum.find_value(socket.assigns.equations, &(&1.card.id == id && &1.card)) ||
      raise ArgumentError, "#{id} is not a pair this surface shows"
  end

  defp numbered_by_name!(socket, id) do
    Enum.find(socket.assigns.findings, &(&1.id == id and numbered_by_name?(&1.kind))) ||
      raise ArgumentError, "#{id} is not an episode numbered by its file name this surface shows"
  end

  defp numbered_by_name?(kind), do: kind == @numbered_by_name

  defp numbered_holding(socket, finding) do
    %{each: each} = Enum.find(socket.assigns.groups, &numbered_by_name?(&1.kind))
    [{:holding, work}] = Map.fetch!(each, finding.id)
    Map.fetch!(socket.assigns.holdings, work)
  end

  defp equation!(socket, id) do
    Enum.find(socket.assigns.equations, &(&1.card.id == id)) ||
      raise ArgumentError, "#{id} is not an equation this surface shows"
  end

  defp gathered(socket) do
    profile = socket.assigns.profile
    {equated, findings} = Enum.split_with(Ingest.open_findings(), &(&1.kind == "equated"))
    undecided = Dedup.undecided()
    equated_ids = for %Finding{detail: %{"candidate" => id}} <- equated, do: id

    equated_pairs =
      Map.new(Repo.all(from c in Candidate, where: c.id in ^equated_ids), &{&1.id, &1})

    cards =
      (undecided ++ Enum.map(equated_ids, &Map.fetch!(equated_pairs, &1)))
      |> Pairs.cards(profile)

    {pairs, equation_cards} = Enum.split(cards, length(undecided))

    equations =
      for {finding, card} <- Enum.zip(equated, equation_cards),
          do: %{finding: finding, card: card}

    affects = Affects.of(findings)
    unverified = unverified()
    damaged = damaged()
    damaged_held = for damage <- damaged, file <- damage.files, do: file.affected
    damaged_files = damaged |> Enum.map(&length(&1.files)) |> Enum.sum()

    socket
    |> assign(:findings, findings)
    |> assign(:groups, grouped(findings, affects))
    |> assign(
      :holdings,
      holdings([unverified.affects, damaged_held | Map.values(affects)], profile)
    )
    |> assign(:unverified, unverified)
    |> assign(:damaged, damaged)
    |> assign(:damaged_files, damaged_files)
    |> assign(:pairs, pairs)
    |> assign(:equations, equations)
    |> assign(
      :outstanding,
      length(findings) + length(equated) + length(pairs) + damaged_files
    )
  end

  defp damaged do
    found = Assets.findings()
    held = found |> Enum.map(& &1.digital_item_id) |> Enum.uniq() |> Affects.items()
    checking = found |> Enum.map(& &1.asset_id) |> Assets.checking()

    for kind <- [:mismatched, :rewritten, :unreadable],
        files = Enum.filter(found, &(damage_kind(&1) == kind)),
        files != [] do
      ids = Enum.map(files, & &1.asset_id)

      %{
        kind: kind,
        files: Enum.map(files, &Map.put(&1, :affected, Map.fetch!(held, &1.digital_item_id))),
        checking: Enum.count(ids, &MapSet.member?(checking, &1)),
        unserved: MapSet.size(StorageServices.unserved(ids)),
        to_check: Enum.reject(ids, &MapSet.member?(checking, &1))
      }
    end
  end

  defp damage_kind(%{outcome: :mismatched, location: location}),
    do: if(Storage.library?(location), do: :rewritten, else: :mismatched)

  defp damage_kind(%{outcome: :unreadable}), do: :unreadable

  defp unverified do
    now = DateTime.utc_now()
    overdue = Assets.overdue(now)
    ids = Enum.map(overdue, & &1.asset_id)
    items = overdue |> Enum.map(& &1.digital_item_id) |> Enum.uniq()
    held = Affects.items(items)
    checking = Assets.checking(ids)
    oldest = overdue |> Enum.map(& &1.due) |> Enum.min(DateTime, fn -> nil end)

    %{
      files: length(overdue),
      days: oldest && Date.diff(DateTime.to_date(now), DateTime.to_date(oldest)),
      affects: items |> Enum.map(&Map.fetch!(held, &1)) |> Enum.uniq(),
      checking: MapSet.size(checking),
      unserved: MapSet.size(StorageServices.unserved(ids, now)),
      to_check: Enum.reject(ids, &MapSet.member?(checking, &1))
    }
  end

  defp grouped(findings, affects) do
    facts = FindingFacts.facts_of_many(findings)

    findings
    |> Enum.group_by(&{&1.stage, &1.kind})
    |> Enum.map(fn {{stage, kind}, held} ->
      held = Enum.sort_by(held, & &1.recorded_at, {:desc, DateTime})

      %{
        key: "#{stage}-#{kind}",
        stage: stage,
        kind: kind,
        words: FindingWords.of(hd(held)),
        findings: held,
        entries: entries(held, affects),
        each: Map.new(held, &{&1.id, Map.fetch!(affects, &1.id)}),
        facts: Map.take(facts, Enum.map(held, & &1.id)),
        count: length(held)
      }
    end)
    |> Enum.sort_by(& &1.count, :desc)
  end

  defp entries(held, affects) do
    held
    |> Enum.group_by(&Map.fetch!(affects, &1.id))
    |> Enum.map(fn {affected, findings} -> %{affected: affected, findings: findings} end)
    |> Enum.sort_by(&hd(&1.findings).recorded_at, {:desc, DateTime})
  end

  defp holdings(affected_lists, profile) do
    works =
      for affected <- affected_lists, {:holding, work} <- affected, uniq: true, do: work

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

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@outstanding}
      announcement={@announcement}
      socket={@socket}
      transport={@transport}
      page="findings"
    >
      <div id="findings" class="w-full px-4 py-8 sm:px-6 lg:px-10">
        <Layouts.flash_group flash={@flash} />

        <header class="mb-6 flex flex-col gap-2">
          <h1 class="text-title-sm font-semibold text-on-surface-strong">Findings</h1>
          <p class="max-w-[55ch] text-body-md text-on-surface-muted">
            {outstanding(@pairs, @equations, @findings, @damaged_files, @unverified.files)}
          </p>
        </header>

        <div
          :if={@decided}
          id="findings-decided"
          class={[
            "mb-6 flex flex-wrap items-center gap-3 rounded-md px-4 py-3",
            "bg-surface-subtle border-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <.icon name="hero-check-circle-mini" class="shrink-0 text-on-surface-muted" />
          <p class="min-w-0 grow text-body-md text-on-surface-strong">{@decided.said}</p>
          <.button
            :if={@decided.at}
            id="findings-decided-open"
            navigate={@decided.at}
            variant="subtle"
            class="shrink-0"
          >
            {@decided.opened}
          </.button>
        </div>

        <ul
          :if={@pairs != [] or @equations != []}
          id="findings-pairs"
          class="mb-10 flex flex-col gap-3"
        >
          <li :for={card <- @pairs}>
            <.pair
              card={card}
              deciding={@deciding[card.id]}
              principal_name={@principal_name}
            />
          </li>

          <li :for={%{card: card} <- @equations}>
            <.pair
              card={card}
              deciding={@deciding[card.id]}
              principal_name={@principal_name}
            />
          </li>
        </ul>

        <ul class="flex flex-col gap-3">
          <li :for={damage <- @damaged}>
            <.damaged damage={damage} holdings={@holdings} />
          </li>
          <li :if={@unverified.files > 0}>
            <.unverified unverified={@unverified} holdings={@holdings} />
          </li>
          <li :for={group <- @groups}>
            <.group group={group} holdings={@holdings} />
          </li>
        </ul>
      </div>
    </Chrome.shell>
    """
  end

  defp outstanding([], [], [], 0, 0), do: "Nothing outstanding"

  defp outstanding(pairs, equations, findings, damaged, unverified) do
    [
      counted(length(pairs), "pair to decide", "pairs to decide"),
      counted(length(equations), "joined by matching", "joined by matching"),
      counted(length(findings), "finding", "findings"),
      counted(damaged, "damaged file", "damaged files"),
      counted(unverified, "file overdue for a check", "files overdue for a check")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp counted(0, _one, _many), do: nil
  defp counted(1, one, _many), do: "1 #{one}"
  defp counted(count, _one, many), do: "#{count} #{many}"

  attr :card, :map, required: true
  attr :deciding, :map, default: nil
  attr :principal_name, :any, required: true

  defp pair(assigns) do
    assigns = assign(assigns, :equation?, not is_nil(assigns.card.candidate.decision))

    ~H"""
    <article
      id={"pair-#{@card.id}"}
      class={[
        "flex flex-col gap-4 rounded-md bg-fill-subtle p-4 lg:px-6 lg:pb-6 lg:pt-3",
        if(@deciding,
          do: "border-[length:var(--sys-border-width-component)] border-border-strong",
          else: "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
        )
      ]}
    >
      <div class="flex flex-col gap-4 lg:flex-row lg:items-start lg:gap-6">
        <div class="grid grow gap-4 lg:grid-cols-[1fr_1.4fr_1fr] lg:gap-6">
          <div class="flex flex-col gap-2">
            <div class="flex flex-wrap items-center gap-3">
              <.icon :if={!@equation?} name={@card.glyph} class="shrink-0" />
              <.icon :if={@equation?} name="hero-link" class="shrink-0" />
              <span
                :if={!@equation?}
                id={"pair-#{@card.id}-badge"}
                class={[PluteusWeb.Standing.wash(:warning), "h-6"]}
              >
                Needs a decision
              </span>
              <span
                :if={@equation?}
                id={"pair-#{@card.id}-badge"}
                class={[
                  "inline-flex h-6 items-center whitespace-nowrap rounded-full px-3 text-body-sm",
                  "text-on-surface-strong",
                  "bg-surface-overlay",
                  "border-[length:var(--sys-border-width-component)] border-border-strong"
                ]}
              >
                Joined by matching
              </span>
            </div>
            <.fact label="Attempted">{@card.attempted}</.fact>
          </div>

          <.fact label="What happened">{@card.happened}</.fact>

          <div class="flex flex-col gap-1">
            <span class="text-caption text-on-surface-muted">Affects</span>
            <.link
              :for={half <- @card.halves}
              id={"pair-#{@card.id}-half-#{half.id}"}
              navigate={half.at}
              class={[
                "min-h-control-height self-start text-body-md text-on-surface-strong underline",
                "decoration-border-strong decoration-[length:var(--sys-border-width-component)]",
                "underline-offset-4"
              ]}
            >
              {half.label}
            </.link>
          </div>
        </div>

        <div class="flex flex-col gap-2 sm:flex-row lg:w-72 lg:shrink-0">
          <.button
            :if={!@equation?}
            type="button"
            id={"decide-how-#{@card.id}"}
            phx-click="decide-how"
            phx-value-id={@card.id}
            aria-expanded={to_string(!!@deciding)}
            aria-controls={"deciding-#{@card.id}"}
            variant={if @deciding, do: "subtle", else: "strong"}
            class="grow"
          >
            Decide how
          </.button>
          <.button
            :if={!@equation?}
            type="button"
            id={"not-the-same-#{@card.id}"}
            phx-click="not-the-same"
            phx-value-id={@card.id}
            variant="subtle"
            class="grow lg:w-34 lg:grow-0"
          >
            Not the same
          </.button>

          <.button
            :if={@equation?}
            type="button"
            id={"seen-#{@card.id}"}
            phx-click="seen"
            phx-value-id={@card.id}
            variant={if @deciding, do: "subtle", else: "strong"}
            class="grow"
          >
            Seen
          </.button>
          <.button
            :if={@equation?}
            type="button"
            id={"not-right-#{@card.id}"}
            phx-click="decide-how"
            phx-value-id={@card.id}
            aria-expanded={to_string(!!@deciding)}
            aria-controls={"deciding-#{@card.id}"}
            aria-label={"Change join of #{Words.isolated(List.first(@card.halves).name)}"}
            variant="subtle"
            class="grow lg:w-34 lg:grow-0"
          >
            Change
          </.button>
        </div>
      </div>

      <Deciding.panel
        :if={@deciding}
        card={@card}
        deciding={@deciding}
        principal_name={@principal_name}
      />
    </article>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <span class="text-caption text-on-surface-muted">{@label}</span>
      <span class="text-body-md text-on-surface-strong">{render_slot(@inner_block)}</span>
    </div>
    """
  end

  @named 5

  attr :group, :map, required: true
  attr :holdings, :map, required: true

  defp group(assigns) do
    affecting = Enum.reject(assigns.group.entries, &(&1.affected == []))

    assigns =
      assigns
      |> assign(:shown, Enum.take(affecting, @named))
      |> assign(:rest, Enum.drop(affecting, @named))

    ~H"""
    <article
      id={"group-#{@group.key}"}
      aria-labelledby={"group-#{@group.key}-title"}
      class={[
        "flex flex-col gap-4 rounded-md p-4",
        "border-[length:var(--sys-border-width-component)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <header class="flex items-start gap-3">
        <.icon name="hero-exclamation-triangle-mini" class="mt-0.5 shrink-0 text-status-warning" />
        <h3
          id={"group-#{@group.key}-title"}
          class="min-w-0 grow text-body-md font-medium text-on-surface-strong"
        >
          {@group.words.title}
        </h3>
        <span class="shrink-0 font-mono text-caption text-on-surface-muted">
          {@group.count}<span class="sr-only"> {times(@group.count)}</span>
        </span>
      </header>

      <dl class="grid gap-3 sm:grid-cols-[10rem_1fr]">
        <dt class="text-caption text-on-surface-muted">Step</dt>
        <dd id={"group-#{@group.key}-step"} class="text-body-md text-on-surface-strong">
          {@group.words.step}
        </dd>

        <dt :if={@group.words.attempted} class="text-caption text-on-surface-muted">Attempted</dt>
        <dd :if={@group.words.attempted} class="text-body-md text-on-surface-strong">
          {@group.words.attempted}
        </dd>

        <dt class="text-caption text-on-surface-muted">What happened</dt>
        <dd class="text-body-md text-on-surface-strong">{@group.words.happened}</dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <ul class="flex flex-col gap-1">
            <li :for={entry <- @shown} class="flex flex-col gap-0.5">
              <.affected :for={affected <- entry.affected} affected={affected} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id={"group-#{@group.key}-rest"} class="mt-1">
            <summary class="min-h-control-height flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              {length(@rest)} more
            </summary>
            <ul class="flex flex-col gap-1">
              <li :for={entry <- @rest} class="flex flex-col gap-0.5">
                <.affected
                  :for={affected <- entry.affected}
                  affected={affected}
                  holdings={@holdings}
                />
              </li>
            </ul>
          </details>
        </dd>

        <dt :if={@group.words.remedy} class="text-caption text-on-surface-muted">
          What may be done
        </dt>
        <dd :if={@group.words.remedy} class="text-body-md text-on-surface-strong">
          {@group.words.remedy}
        </dd>
      </dl>

      <div class="flex flex-wrap gap-3">
        <.button
          :if={numbered_by_name?(@group.kind)}
          type="button"
          id={"number-group-#{@group.key}"}
          phx-click="number-group-from-names"
          phx-value-key={@group.key}
          variant="strong"
        >
          {number_all(@group.count)}
        </.button>
        <.button
          type="button"
          id={"clear-group-#{@group.key}"}
          phx-click="clear-group"
          phx-value-key={@group.key}
          variant={if numbered_by_name?(@group.kind), do: "subtle", else: "strong"}
        >
          {clear_all(@group.count)}
        </.button>
      </div>

      <details id={"records-#{@group.key}"}>
        <summary
          id={"records-#{@group.key}-summary"}
          class="min-h-control-height flex cursor-pointer items-center text-body-sm text-on-surface-strong"
        >
          Each finding
        </summary>
        <ul class="flex flex-col">
          <li
            :for={entry <- @group.entries}
            class={[
              "flex flex-col gap-1 py-3",
              "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
            ]}
          >
            <span :for={affected <- entry.affected}>
              <.affected affected={affected} holdings={@holdings} />
            </span>
            <.finding
              :for={finding <- entry.findings}
              finding={finding}
              facts={Map.fetch!(@group.facts, finding.id)}
            />
          </li>
        </ul>
      </details>
    </article>
    """
  end

  defp times(1), do: "finding"
  defp times(_many), do: "findings"

  attr :unverified, :map, required: true
  attr :holdings, :map, required: true

  defp unverified(assigns) do
    affects = assigns.unverified.affects

    assigns =
      assigns
      |> assign(:shown, Enum.take(affects, @named))
      |> assign(:rest, Enum.drop(affects, @named))
      |> assign(:held, Enum.count(affects, &match?({:holding, _work}, &1)))

    ~H"""
    <article
      id="unverified"
      aria-labelledby="unverified-title"
      class={[
        "flex flex-col gap-4 rounded-md p-4",
        "border-[length:var(--sys-border-width-component)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <header class="flex items-start gap-3">
        <.icon name="integrity-overdue-mini" class="mt-0.5 shrink-0 text-status-warning" />
        <h3 id="unverified-title" class="min-w-0 grow text-body-md font-medium text-on-surface-strong">
          Not checked within their interval
        </h3>
        <span class="shrink-0 font-mono text-caption text-on-surface-muted">
          {@unverified.files}<span class="sr-only"> {files(@unverified.files)}</span>
        </span>
      </header>

      <dl class="grid gap-3 sm:grid-cols-[10rem_1fr]">
        <dt class="text-caption text-on-surface-muted">Attempted</dt>
        <dd class="text-body-md text-on-surface-strong">Scheduled integrity check</dd>

        <dt class="text-caption text-on-surface-muted">What happened</dt>
        <dd id="unverified-happened" class="text-body-md text-on-surface-strong">
          {overdue_said(@unverified.days)}
        </dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <p :if={@held > 0} id="unverified-affects" class="text-body-md text-on-surface-strong">
            {@held} {holdings_word(@held)}
          </p>
          <ul class="mt-1 flex flex-col gap-1">
            <li :for={affected <- @shown}>
              <.affected affected={affected} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id="unverified-rest" class="mt-1">
            <summary class="min-h-control-height flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              {length(@rest)} more
            </summary>
            <ul class="flex flex-col gap-1">
              <li :for={affected <- @rest}>
                <.affected affected={affected} holdings={@holdings} />
              </li>
            </ul>
          </details>
        </dd>
      </dl>

      <p
        :if={@unverified.checking > 0}
        id="unverified-checking"
        class="flex items-start gap-2 text-body-md text-on-surface-strong"
      >
        <.icon name="hero-arrow-path-mini" class="mt-0.5 shrink-0 text-on-surface-muted" />
        {checking_said(@unverified.checking, @unverified.files)}{unserved_said(@unverified.unserved)}
      </p>

      <div :if={@unverified.to_check != []} class="flex flex-wrap gap-3">
        <.button type="button" id="verify-now" phx-click="verify-now" variant="primary">
          Verify now
        </.button>
      </div>
    </article>
    """
  end

  defp files(1), do: "file"
  defp files(_many), do: "files"

  defp holdings_word(1), do: "holding"
  defp holdings_word(_many), do: "holdings"

  defp overdue_said(0), do: "Oldest due today"
  defp overdue_said(1), do: "Oldest overdue 1 day"
  defp overdue_said(days), do: "Oldest overdue #{days} days"

  defp checking_said(1, 1), do: "Checking"
  defp checking_said(files, files), do: "Checking all #{files}"
  defp checking_said(checking, files), do: "Checking #{checking} of #{files}"

  defp unserved_said(0), do: ""
  defp unserved_said(files), do: " · #{files} waiting for a storage service"

  attr :damage, :map, required: true
  attr :holdings, :map, required: true

  defp damaged(assigns) do
    files = assigns.damage.files

    assigns =
      assigns
      |> assign(:key, Atom.to_string(assigns.damage.kind))
      |> assign(:count, length(files))
      |> assign(:shown, Enum.take(files, @named))
      |> assign(:rest, Enum.drop(files, @named))

    ~H"""
    <article
      id={"damaged-#{@key}"}
      aria-labelledby={"damaged-#{@key}-title"}
      class={[
        "flex flex-col gap-4 rounded-md p-4",
        "border-[length:var(--sys-border-width-component)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <header class="flex items-start gap-3">
        <.icon name="hero-exclamation-circle-mini" class="mt-0.5 shrink-0 text-status-error" />
        <h3
          id={"damaged-#{@key}-title"}
          class="min-w-0 grow text-body-md font-medium text-on-surface-strong"
        >
          {damage_title(@damage.kind, @count)}
        </h3>
        <span class="shrink-0 font-mono text-caption text-on-surface-muted">
          {@count}<span class="sr-only"> {files(@count)}</span>
        </span>
      </header>

      <dl class="grid gap-3 sm:grid-cols-[10rem_1fr]">
        <dt class="text-caption text-on-surface-muted">Attempted</dt>
        <dd class="text-body-md text-on-surface-strong">Integrity check</dd>

        <dt :if={damage_happened(@damage.kind)} class="text-caption text-on-surface-muted">
          What happened
        </dt>
        <dd
          :if={damage_happened(@damage.kind)}
          id={"damaged-#{@key}-happened"}
          class="text-body-md text-on-surface-strong"
        >
          {damage_happened(@damage.kind)}
        </dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <ul class="flex flex-col gap-2">
            <li :for={file <- @shown}>
              <.damaged_file file={file} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id={"damaged-#{@key}-rest"} class="mt-1">
            <summary class="min-h-control-height flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              {length(@rest)} more
            </summary>
            <ul class="flex flex-col gap-2">
              <li :for={file <- @rest}>
                <.damaged_file file={file} holdings={@holdings} />
              </li>
            </ul>
          </details>
        </dd>

        <dt class="text-caption text-on-surface-muted">What may be done</dt>
        <dd id={"damaged-#{@key}-remedy"} class="text-body-md text-on-surface-strong">
          {damage_remedy(@damage.kind)}
        </dd>
      </dl>

      <p
        :if={@damage.checking > 0}
        id={"damaged-#{@key}-checking"}
        class="flex items-start gap-2 text-body-md text-on-surface-strong"
      >
        <.icon name="hero-arrow-path-mini" class="mt-0.5 shrink-0 text-on-surface-muted" />
        {checking_said(@damage.checking, @count)}{unserved_said(@damage.unserved)}
      </p>

      <div :if={@damage.to_check != []} class="flex flex-wrap gap-3">
        <.button
          type="button"
          id={"check-again-#{@key}"}
          phx-click="check-again"
          phx-value-kind={@key}
          variant="strong"
        >
          Check again
        </.button>
      </div>
    </article>
    """
  end

  attr :file, :map, required: true
  attr :holdings, :map, required: true

  defp damaged_file(assigns) do
    ~H"""
    <span id={"damaged-file-#{@file.asset_id}"} class="flex flex-col gap-0.5">
      <.affected affected={@file.affected} holdings={@holdings} />
      <span class="text-body-sm text-on-surface-muted">
        <bdi class="font-mono">{kept(@file.location)}</bdi>
        · checked {Calendar.strftime(@file.occurred_at, "%-d %B %Y")}
      </span>
      <dl
        :if={@file.reason}
        id={"damaged-file-#{@file.asset_id}-reason"}
        class="flex gap-2 text-caption"
      >
        <dt class="shrink-0 text-on-surface-muted">{FindingFacts.label!("error")}</dt>
        <dd class="min-w-0 break-words text-on-surface-strong">{@file.reason}</dd>
      </dl>
    </span>
    """
  end

  defp kept(location) do
    if Storage.library?(location) do
      {root, path} = Storage.library_name_and_path!(location)
      "#{root}/#{path}"
    else
      "storage/#{location}"
    end
  end

  defp damage_title(:mismatched, 1), do: "Changed since it arrived"
  defp damage_title(:mismatched, _many), do: "Changed since they arrived"
  defp damage_title(:rewritten, _count), do: "Changed in the library's folders"
  defp damage_title(:unreadable, _count), do: "Could not be read"

  defp damage_happened(:mismatched), do: nil
  defp damage_happened(:rewritten), do: "Size and modification time unchanged"
  defp damage_happened(:unreadable), do: nil

  defp damage_remedy(:mismatched), do: "Restore from backup"

  defp damage_remedy(:rewritten),
    do: "Give a deliberately rewritten file a new modification time, or restore it from backup"

  defp damage_remedy(:unreadable), do: "Make its storage reachable, or restore it from backup"

  defp clear_all(1), do: "Clear"
  defp clear_all(count), do: "Clear all #{count}"

  defp number_all(1), do: "Number it"
  defp number_all(count), do: "Number all #{count} from their file names"

  defp numbered_shown(socket, 0, taken) do
    said = left_unnumbered(taken)
    socket |> put_flash(:error, said) |> assign(:announcement, said)
  end

  defp numbered_shown(socket, numbered, taken) do
    said = numbered_said(numbered, taken)
    assign(socket, decided: %{said: said, at: nil, opened: nil}, announcement: said)
  end

  defp numbered_said(1, 0), do: "1 episode numbered"
  defp numbered_said(numbered, 0), do: "#{numbered} episodes numbered"

  defp numbered_said(numbered, taken),
    do: "#{numbered_said(numbered, 0)} · #{left_unnumbered(taken)}"

  defp left_unnumbered(1), do: "1 not numbered · place taken by another episode"
  defp left_unnumbered(count), do: "#{count} not numbered · places taken by other episodes"

  defp episode_named(%{"season" => 0, "episode" => episode}), do: "special #{episode}"

  defp episode_named(%{"season" => season, "episode" => episode}),
    do: "season #{season}, episode #{episode}"

  attr :affected, :any, required: true
  attr :holdings, :map, required: true

  defp affected(%{affected: {:holding, work}} = assigns) do
    assigns = assign(assigns, :holding, Map.fetch!(assigns.holdings, work))

    ~H"""
    <.link
      navigate={@holding.at}
      dir="auto"
      class="text-body-md text-on-surface-strong underline decoration-border-strong underline-offset-4"
    >
      {@holding.name}
    </.link>
    """
  end

  defp affected(%{affected: {:arrived, path}} = assigns) do
    assigns = assign(assigns, :path, path)

    ~H"""
    <bdi class="font-mono text-body-sm text-on-surface-strong">inbox/{@path}</bdi>
    """
  end

  defp affected(%{affected: {:in_library, root, path}} = assigns) do
    assigns = assign(assigns, root: root, path: path)

    ~H"""
    <bdi class="font-mono text-body-sm text-on-surface-strong">{@root}/{@path}</bdi>
    """
  end

  defp affected(%{affected: {:bytes, location}} = assigns) do
    assigns = assign(assigns, :location, location)

    ~H"""
    <bdi class="font-mono text-body-sm text-on-surface-strong">storage/{@location}</bdi>
    """
  end

  defp affected(%{affected: {:corpus, corpus}} = assigns) do
    assigns = assign(assigns, :name, Matching.name!(corpus))

    ~H"""
    <span class="text-body-md text-on-surface-strong">{@name}</span>
    """
  end

  defp affected(%{affected: {:artist, id}} = assigns) do
    assigns = assign(assigns, :id, id)

    ~H"""
    <span class="text-body-md text-on-surface-strong">
      MusicBrainz artist <span class="font-mono text-body-sm">{@id}</span>
    </span>
    """
  end

  defp affected(%{affected: {:gone, _res}} = assigns) do
    ~H"""
    <span class="text-body-md text-on-surface-muted">No longer held</span>
    """
  end

  attr :finding, :map, required: true
  attr :facts, :list, required: true

  defp finding(assigns) do
    ~H"""
    <div class="flex flex-wrap items-start gap-3">
      <span class="flex min-w-0 grow flex-col gap-1">
        <span class="font-mono text-caption text-on-surface-muted">
          {Calendar.strftime(@finding.recorded_at, "%-d %B %Y, %H:%M")}
        </span>

        <dl :if={@facts != []} data-facts class="flex flex-col gap-0.5">
          <div :for={{label, value} <- @facts} class="flex gap-2">
            <dt class="shrink-0 text-caption text-on-surface-muted">{label}</dt>
            <dd class="min-w-0 whitespace-pre-wrap break-words text-caption text-on-surface-strong">
              {value}
            </dd>
          </div>
        </dl>
      </span>

      <.button
        :if={numbered_by_name?(@finding.kind)}
        type="button"
        id={"number-#{@finding.id}"}
        phx-click="number-from-name"
        phx-value-id={@finding.id}
        variant="subtle"
        class="shrink-0"
      >
        Number it
      </.button>
      <.button
        type="button"
        id={"clear-#{@finding.id}"}
        phx-click="clear"
        phx-value-id={@finding.id}
        variant="subtle"
        class="shrink-0"
      >
        Clear
      </.button>
    </div>
    """
  end
end
