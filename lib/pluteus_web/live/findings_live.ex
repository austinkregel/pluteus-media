defmodule PluteusWeb.FindingsLive do
  @moduledoc """
  What a stage could not do, or would not guess about ([spec-04] §9, [spec-10] §16.1), and
  the pairs of holdings nobody has decided (spec-03 §8.3).

  Findings belong to the household: one list, and every member sees the same one. Clearing
  is attributed to whoever cleared it.

  A pair nobody has decided is a card. "Decide how" opens the levels inside it, each said
  in the words of what the two are and described by what deciding it would do, with the
  name that survives chosen beside them; "Not the same" decides them distinct, which keeps
  the pair from being raised again ([spec-05] §8.5). Nothing is chosen until a person
  chooses it.

  An equation matching performed ([spec-05] §8.4) is a card too, saying what it joined.
  "Seen" clears the report and leaves the equation standing. "Not right?" opens the same
  levels with matching's own checked, and whatever is decided there replaces matching's
  decision exactly (`Pluteus.Dedup.redecide/4`): the two separated again, or joined at
  another level, or kept under the other name.

  Other findings are grouped by what went wrong and by the stage that raised them, one card
  per group.

  An episode numbered only by its file name is numbered from it by "Number it", or all of a
  card's at once, at the season and episode the name gives. One whose place another episode
  holds stays as it is. Clearing it leaves the episode in its series without a place.

  Files not checked within their interval are one card (spec-03 §5.3). It is not cleared;
  "Verify now" queues a check for each file. The card is drawn again as each check finishes.

  Files a check found damaged are a card for each outcome: changed since they arrived;
  changed in a library root's folders without their size or time changing; and not readable
  at all. Nothing here repairs one (spec-03 §5.4). The card says where each is kept, and
  "Check again" checks it once more.
  """

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Design.Glyphs
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Affects
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias PluteusWeb.Absence
  alias PluteusWeb.Chrome
  alias PluteusWeb.Deciding
  alias PluteusWeb.Interface
  alias PluteusWeb.Members
  alias PluteusWeb.Pairs
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  # An episode its file name alone numbers: a person numbers it from the name, or clears it.
  @numbered_by_name "numbered_only_by_file_name"

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket), do: :ok = Assets.subscribe_checked()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:announcement, "")
     |> assign(:states, vocabulary())
     |> assign(:deciding, %{})
     |> assign(:decided, nil)
     |> gathered()}
  end

  # A pair given in the params opens its levels.
  @impl Phoenix.LiveView
  def handle_params(%{"pair" => id}, _uri, socket) do
    card = card!(socket, id)

    {:noreply,
     update(socket, :deciding, &Map.put(&1, id, Deciding.open(card, socket.assigns.principal_id)))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # A check finishing changes what the household knows of a file, whichever it was.
  @impl Phoenix.LiveView
  def handle_info({:checked, _asset}, socket), do: {:noreply, gathered(socket)}

  # The §5.2 states in their two groups, each with its A.8.8 marker. Marker names are built
  # here rather than in a template: a glyph name assembled at render time is missing from the
  # stylesheet build and has no rule (A.9.5). *Held* comes first and has no marker (A.8.8).
  defp vocabulary do
    markers =
      Map.new(Glyphs.markers(), fn {state, _contour, _field, _mark} ->
        {String.replace(state, "-", "_"), "state-#{state}-mini"}
      end)

    marked = fn states ->
      for {state, name, means} <- states, do: {state, name, marker(markers, state), means}
    end

    [
      {"Established by the catalogue and the derivation record", marked.(Absence.established())},
      {"Asserted by a person", marked.(Absence.asserted())}
    ]
  end

  defp marker(_markers, "held"), do: nil
  defp marker(markers, state), do: Map.fetch!(markers, state)

  @impl Phoenix.LiveView
  def handle_event("clear", %{"id" => id}, socket) do
    case Ingest.clear_finding(id, socket.assigns.principal_id) do
      {:ok, _finding} ->
        {:noreply, socket |> gathered() |> assign(:announcement, "Cleared.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "That was not cleared: #{inspect(reason)}")}
    end
  end

  # Clears every finding in the group in one transaction, so a failure part way clears none.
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

    said = "Cleared #{Words.number(group.count)}."

    {:noreply, socket |> gathered() |> assign(:announcement, said)}
  end

  def handle_event("number-from-name", %{"id" => id}, socket) do
    finding = numbered_by_name!(socket, id)
    holding = numbered_holding(socket, finding)
    place = episode_named(finding.detail)

    case Place.number_from_file_name(finding.id, socket.assigns.principal_id) do
      {:ok, _position} ->
        notice = %{
          said: "You put #{Words.isolated(holding.name)} at #{place}.",
          at: holding.at,
          opened: "Open the episode"
        }

        {:noreply, socket |> gathered() |> assign(decided: notice, announcement: notice.said)}

      {:error, :position_taken} ->
        said =
          "Another episode already holds #{place}, so #{Words.isolated(holding.name)} " <>
            "was not numbered."

        {:noreply, socket |> gathered() |> put_flash(:error, said) |> assign(:announcement, said)}
    end
  end

  # Each episode is numbered on its own: one whose place another holds stays as it is, and
  # the rest are numbered.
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

  # Queues a check for each file not already being checked. The worker runs one check per
  # file at a time.
  def handle_event("verify-now", _params, %{assigns: %{unverified: %{to_check: []}}}),
    do: raise(ArgumentError, "every file this surface names is being checked already")

  def handle_event("verify-now", _params, socket) do
    ids = socket.assigns.unverified.to_check
    :ok = Assets.check_now(ids)

    said = "Checking #{Words.number(length(ids))} #{files(length(ids))}."

    {:noreply, socket |> gathered() |> assign(:announcement, said)}
  end

  # Checks again the files of a damage outcome this surface shows, except any already waiting.
  def handle_event("check-again", %{"kind" => kind}, socket) do
    damage =
      Enum.find(socket.assigns.damaged, &(Atom.to_string(&1.kind) == kind)) ||
        raise ArgumentError, "#{kind} is not damage this surface shows"

    case damage.to_check do
      [] ->
        raise ArgumentError, "every #{kind} file this surface names is being checked already"

      ids ->
        :ok = Assets.check_now(ids)
        said = "Checking #{Words.number(length(ids))} #{files(length(ids))} again."

        {:noreply, socket |> gathered() |> assign(:announcement, said)}
    end
  end

  # Clears an equation's report; the equation stands.
  def handle_event("seen", %{"id" => id}, socket) do
    %{finding: finding} = equation!(socket, id)
    {:ok, _cleared} = Ingest.clear_finding(finding.id, socket.assigns.principal_id)

    {:noreply, socket |> gathered() |> assign(:announcement, "Cleared.")}
  end

  # Opens the levels with nothing chosen for a pair, and with matching's decision chosen for an
  # equation (`PluteusWeb.Deciding.open/2`).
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

  # Clears an equation's report when its decision is made.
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

  # Removes the card's decision panel and shows what the decision did.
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
     |> put_flash(:error, "Someone decided these while this page was open.")}
  end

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

  # The episode a finding offers a place to, as this surface names and links it.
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

    # The cards for every pair and equation are built in one call.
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

  # The files whose latest check found them damaged, one card per outcome: each with the
  # holding it belongs to, where it is kept, and whether a check is already waiting for it.
  # The rewritten outcome is a mismatched file in a library root, whose size and modification
  # time are as recorded (spec-03 §5.4).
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
        to_check: Enum.reject(ids, &MapSet.member?(checking, &1))
      }
    end
  end

  defp damage_kind(%{outcome: :mismatched, location: location}),
    do: if(Storage.library?(location), do: :rewritten, else: :mismatched)

  defp damage_kind(%{outcome: :unreadable}), do: :unreadable

  # The files not checked within their interval: what they belong to, how long the
  # longest overdue has been, and which of them a check is already waiting or running for.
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
      to_check: Enum.reject(ids, &MapSet.member?(checking, &1))
    }
  end

  # Findings are newest first within a group, and groups are largest first. A group is one kind
  # at one stage.
  defp grouped(findings, affects) do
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
        affects: held |> Enum.flat_map(&Map.fetch!(affects, &1.id)) |> Enum.uniq(),
        each: Map.new(held, &{&1.id, Map.fetch!(affects, &1.id)}),
        count: length(held)
      }
    end)
    |> Enum.sort_by(& &1.count, :desc)
  end

  # The name and address of every holding a finding affects, resolved in one pass.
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
      principal_name={@principal_name}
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
          <h1 class="text-title-lg font-medium text-on-surface-strong">Findings</h1>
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

        <.vocabulary states={@states} />
      </div>
    </Chrome.shell>
    """
  end

  # The line beneath the heading says what the page holds, each kind counted in words.
  defp outstanding([], [], [], 0, 0), do: "Nothing is outstanding."

  defp outstanding(pairs, equations, findings, damaged, unverified) do
    [
      counted(length(pairs), "pair to decide", "pairs to decide"),
      counted(length(equations), "thing matching did", "things matching did"),
      counted(length(findings), "finding", "findings"),
      counted(damaged, "file a check found damaged", "files a check found damaged"),
      counted(
        unverified,
        "file not checked within its interval",
        "files not checked within their interval"
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> said_together()
    |> Words.capitalized()
    |> Kernel.<>(".")
  end

  defp counted(0, _one, _many), do: nil
  defp counted(1, one, _many), do: "one #{one}"
  defp counted(count, _one, many), do: "#{Words.number(count)} #{many}"

  # Clauses are joined with commas, and the last with ", and".
  defp said_together([one]), do: one

  defp said_together(clauses),
    do: Enum.join(Enum.drop(clauses, -1), ", ") <> ", and " <> List.last(clauses)

  attr :card, :map, required: true
  attr :deciding, :map, default: nil
  attr :principal_name, :any, required: true

  # One card for an undecided pair or an equation. An open card has the strong border.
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
                class={[
                  "inline-flex h-6 items-center whitespace-nowrap rounded-full px-3 text-body-sm",
                  "bg-status-warning text-on-status-warning forced-color-adjust-none"
                ]}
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
                "min-h-target-touch self-start text-body-md text-on-surface-strong underline",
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
            aria-label={"Not right? Change what matching decided about #{Words.isolated(List.first(@card.halves).name)}"}
            variant="subtle"
            class="grow lg:w-34 lg:grow-0"
          >
            Not right?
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

  # The §5.2 states with their A.8.8 markers. *Held* has none; its row keeps the marker's width
  # empty.
  attr :states, :list, required: true

  defp vocabulary(assigns) do
    ~H"""
    <section id="findings-vocabulary" aria-labelledby="vocabulary-heading" class="mt-10">
      <h2 id="vocabulary-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
        The eight states a value can be in
      </h2>

      <div class="grid gap-6 sm:grid-cols-2">
        <section
          :for={{{heading, states}, at} <- Enum.with_index(@states)}
          aria-labelledby={"vocabulary-group-#{at}"}
        >
          <h3
            id={"vocabulary-group-#{at}"}
            class="mb-2 text-body-md font-medium text-on-surface-strong"
          >
            {heading}
          </h3>
          <dl class="flex flex-col gap-2">
            <div :for={{state, name, glyph, means} <- states} class="flex items-start gap-3 py-1">
              <dt id={"vocabulary-#{state}"} class="flex w-44 shrink-0 items-center gap-2">
                <.icon :if={glyph} name={glyph} class="shrink-0 text-on-surface-muted" />
                <span :if={!glyph} aria-hidden="true" class="size-5 shrink-0"></span>
                <span class="text-body-sm text-on-surface-strong">{name}</span>
              </dt>
              <dd class="text-body-sm text-on-surface-muted">{means}</dd>
            </div>
          </dl>
        </section>
      </div>
    </section>
    """
  end

  # The number of affected holdings a group card names before the rest are behind one control.
  @named 5

  # A.9.3 finding card: what was attempted, what happened, what it affects and what may be
  # done. One card per kind at a stage; each finding stays reachable beneath it, with what was
  # recorded.
  attr :group, :map, required: true
  attr :holdings, :map, required: true

  defp group(assigns) do
    assigns =
      assigns
      |> assign(:shown, Enum.take(assigns.group.affects, @named))
      |> assign(:rest, Enum.drop(assigns.group.affects, @named))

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
        <dt class="text-caption text-on-surface-muted">Attempted</dt>
        <dd class="text-body-md text-on-surface-strong">{@group.words.attempted}</dd>

        <dt class="text-caption text-on-surface-muted">What happened</dt>
        <dd class="text-body-md text-on-surface-strong">{@group.words.happened}</dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <ul class="flex flex-col gap-1">
            <li :for={affected <- @shown}>
              <.affected affected={affected} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id={"group-#{@group.key}-rest"} class="mt-1">
            <summary class="min-h-target-touch flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              And {length(@rest)} more
            </summary>
            <ul class="flex flex-col gap-1">
              <li :for={affected <- @rest}>
                <.affected affected={affected} holdings={@holdings} />
              </li>
            </ul>
          </details>
        </dd>

        <dt class="text-caption text-on-surface-muted">What may be done</dt>
        <dd class="text-body-md text-on-surface-strong">{@group.words.remedy}</dd>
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
          class="min-h-target-touch flex cursor-pointer items-center text-body-sm text-on-surface-strong"
        >
          What was recorded, one by one
        </summary>
        <ul class="flex flex-col">
          <li :for={finding <- @group.findings}>
            <.finding
              finding={finding}
              affects={Map.fetch!(@group.each, finding.id)}
              holdings={@holdings}
            />
          </li>
        </ul>
      </details>
    </article>
    """
  end

  defp times(1), do: "finding"
  defp times(_many), do: "findings"

  # A.9.3 finding for files not checked within their interval. Not checked is not damaged
  # (§16.3), so it carries the overdue glyph rather than the warning triangle.
  attr :unverified, :map, required: true
  attr :holdings, :map, required: true

  defp unverified(assigns) do
    affects = assigns.unverified.affects

    assigns =
      assigns
      |> assign(:shown, Enum.take(affects, @named))
      |> assign(:rest, Enum.drop(affects, @named))
      |> assign(
        :affects_said,
        unverified_affects(
          Enum.count(affects, &match?({:holding, _work}, &1)),
          assigns.unverified.days
        )
      )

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
          {unverified_happened(@unverified)} A file not checked is not known to be damaged; a check says whether it is.
        </dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <p :if={@affects_said} id="unverified-affects" class="text-body-md text-on-surface-strong">
            {@affects_said}
          </p>
          <ul class="mt-1 flex flex-col gap-1">
            <li :for={affected <- @shown}>
              <.affected affected={affected} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id="unverified-rest" class="mt-1">
            <summary class="min-h-target-touch flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              And {length(@rest)} more
            </summary>
            <ul class="flex flex-col gap-1">
              <li :for={affected <- @rest}>
                <.affected affected={affected} holdings={@holdings} />
              </li>
            </ul>
          </details>
        </dd>

        <dt class="text-caption text-on-surface-muted">What may be done</dt>
        <dd class="text-body-md text-on-surface-strong">
          Verify now reads every byte of each file and compares it with what was recorded
          when it arrived. A file found intact leaves this card.
        </dd>
      </dl>

      <p
        :if={@unverified.checking > 0}
        id="unverified-checking"
        class="flex items-start gap-2 text-body-md text-on-surface-strong"
      >
        <.icon name="hero-arrow-path-mini" class="mt-0.5 shrink-0 text-on-surface-muted" />
        {checking_said(@unverified.checking, @unverified.files)}
      </p>

      <div :if={@unverified.to_check != []} class="flex flex-wrap gap-3">
        <.button type="button" id="verify-now" phx-click="verify-now" variant="strong">
          Verify now
        </.button>
      </div>
    </article>
    """
  end

  defp files(1), do: "file"
  defp files(_many), do: "files"

  defp unverified_happened(%{files: 1}), do: "One file is past its interval."

  defp unverified_happened(%{files: files}),
    do: "#{Words.capitalized(Words.number(files))} files are past their interval."

  # The holdings counted, and how long the longest overdue has gone past its date.
  defp unverified_affects(held, days) do
    case Enum.reject(
           [held > 0 && "#{held} #{holdings_word(held)}", days && overdue_said(days)],
           &(&1 in [nil, false])
         ) do
      [] -> nil
      said -> said |> Enum.join(", ") |> Words.capitalized()
    end
  end

  defp holdings_word(1), do: "holding"
  defp holdings_word(_many), do: "holdings"

  defp overdue_said(0), do: "the oldest fell due today"
  defp overdue_said(1), do: "oldest overdue 1 day"
  defp overdue_said(days), do: "oldest overdue #{days} days"

  defp checking_said(1, 1),
    do: "It is being checked now, and leaves this card once it is found intact."

  defp checking_said(2, 2),
    do: "Both are being checked now. Each leaves this card once it is found intact."

  defp checking_said(files, files),
    do:
      "All #{Words.number(files)} are being checked now. Each leaves this card once it is " <>
        "found intact."

  defp checking_said(1, _files), do: "One of them is being checked now."

  defp checking_said(checking, _files),
    do: "#{Words.capitalized(Words.number(checking))} of them are being checked now."

  # A.9.3 finding for files a check found damaged, one card per outcome. Each file is named by
  # its holding and by where it is kept (spec-03 §5.4); nothing here writes over it. Damage
  # carries the error glyph and hue.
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
        <dd class="text-body-md text-on-surface-strong">
          Checking each file against what was recorded when it arrived
        </dd>

        <dt class="text-caption text-on-surface-muted">What happened</dt>
        <dd id={"damaged-#{@key}-happened"} class="text-body-md text-on-surface-strong">
          {damage_happened(@damage.kind, @count)}
        </dd>

        <dt class="text-caption text-on-surface-muted">Affects</dt>
        <dd>
          <ul class="flex flex-col gap-2">
            <li :for={file <- @shown}>
              <.damaged_file file={file} holdings={@holdings} />
            </li>
          </ul>
          <details :if={@rest != []} id={"damaged-#{@key}-rest"} class="mt-1">
            <summary class="min-h-target-touch flex cursor-pointer items-center text-body-sm text-on-surface-strong">
              And {length(@rest)} more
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
        {checking_said(@damage.checking, @count)}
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
    assigns = assign(assigns, :kept, kept(assigns.file.location))

    ~H"""
    <span id={"damaged-file-#{@file.asset_id}"} class="flex flex-col gap-0.5">
      <.affected affected={@file.affected} holdings={@holdings} />
      <span class="text-body-sm text-on-surface-muted">
        <%= case @kept do %>
          <% {:in_library, root, path} -> %>
            Kept at <bdi class="font-mono">{path}</bdi> in the library's {root} folder
          <% {:owned, location} -> %>
            Kept at <span class="font-mono">{location}</span>
        <% end %>
        · checked {Calendar.strftime(@file.occurred_at, "%-d %B %Y")}
      </span>
    </span>
    """
  end

  defp kept(location) do
    if Storage.library?(location) do
      {root, path} = Storage.library_name_and_path!(location)
      {:in_library, root, path}
    else
      {:owned, location}
    end
  end

  defp damage_title(:mismatched, 1), do: "Changed since it arrived"
  defp damage_title(:mismatched, _many), do: "Changed since they arrived"
  defp damage_title(:rewritten, _count), do: "Changed in the library's folders"
  defp damage_title(:unreadable, _count), do: "Could not be read"

  defp damage_happened(:mismatched, 1),
    do:
      "The bytes of one file no longer match what was recorded when it arrived. Nothing " <>
        "has been written over or replaced."

  defp damage_happened(:mismatched, count),
    do:
      "The bytes of #{Words.number(count)} files no longer match what was recorded when " <>
        "they arrived. Nothing has been written over or replaced."

  defp damage_happened(:rewritten, 1),
    do:
      "The bytes of one file in the library's folders no longer match what was recorded " <>
        "when it arrived, though its size and the time it was last changed are as they " <>
        "were. It may have been rewritten by a program that kept its old time, or it may " <>
        "be damaged. Nothing has been written over or replaced."

  defp damage_happened(:rewritten, count),
    do:
      "The bytes of #{Words.number(count)} files in the library's folders no longer match " <>
        "what was recorded when they arrived, though their sizes and the times they were " <>
        "last changed are as they were. They may have been rewritten by a program that " <>
        "kept their old times, or they may be damaged. Nothing has been written over or " <>
        "replaced."

  defp damage_happened(:unreadable, 1),
    do: "One file could not be read where it is kept."

  defp damage_happened(:unreadable, count),
    do: "#{Words.capitalized(Words.number(count))} files could not be read where they are kept."

  defp damage_remedy(:mismatched),
    do: "Put the backup copy of each back where it is kept, then check it again."

  defp damage_remedy(:rewritten),
    do:
      "Where a program rewrote a file on purpose, as some tag editors do while keeping its " <>
        "old time, give it a new modification time and the next look through the " <>
        "library's folders reads it again as the file it now is. Otherwise put the copy " <>
        "from the library's own backup back where it is kept, then check it again."

  defp damage_remedy(:unreadable),
    do:
      "Make the storage it is kept on reachable again, or put the backup copy back where it " <>
        "is kept, then check it again."

  defp clear_all(1), do: "Clear"
  defp clear_all(count), do: "Clear all #{Words.number(count)}"

  defp number_all(1), do: "Number it"
  defp number_all(count), do: "Number all #{Words.number(count)} from their file names"

  # What numbering a card's episodes did, shown where a decision's outcome is shown; where
  # none was numbered, shown as the error it is.
  defp numbered_shown(socket, 0, taken) do
    said = left_unnumbered(taken)
    socket |> put_flash(:error, said) |> assign(:announcement, said)
  end

  defp numbered_shown(socket, numbered, taken) do
    said = numbered_said(numbered, taken)
    assign(socket, decided: %{said: said, at: nil, opened: nil}, announcement: said)
  end

  defp numbered_said(1, 0), do: "You numbered one episode from its file name."

  defp numbered_said(numbered, 0),
    do: "You numbered #{Words.number(numbered)} episodes from their file names."

  defp numbered_said(numbered, taken),
    do: "#{numbered_said(numbered, 0)} #{left_unnumbered(taken)}"

  defp left_unnumbered(1),
    do: "One was left as it was: another episode already holds the place its file name gives."

  defp left_unnumbered(count),
    do:
      "#{Words.capitalized(Words.number(count))} were left as they were: another episode " <>
        "already holds the place each one's file name gives."

  defp episode_named(%{"season" => 0, "episode" => episode}), do: "special #{episode}"

  defp episode_named(%{"season" => season, "episode" => episode}),
    do: "season #{season}, episode #{episode}"

  # What a finding is about, said as the thing a person recognises: a holding by its name,
  # leading to it, and anything nothing holds said as what it is.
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
    <span class="text-body-md text-on-surface-strong">
      <bdi class="font-mono text-body-sm">{@path}</bdi>, as it arrived in the inbox
    </span>
    """
  end

  defp affected(%{affected: {:in_library, root, path}} = assigns) do
    assigns = assign(assigns, root: root, path: path)

    ~H"""
    <span class="text-body-md text-on-surface-strong">
      <bdi class="font-mono text-body-sm">{@path}</bdi>, in the library's {@root} folder
    </span>
    """
  end

  defp affected(%{affected: {:bytes, location}} = assigns) do
    assigns = assign(assigns, :location, location)

    ~H"""
    <span class="text-body-md text-on-surface-strong">
      The file at <span class="font-mono text-body-sm">{@location}</span> in storage
    </span>
    """
  end

  defp affected(%{affected: {:corpus, name}} = assigns) do
    assigns = assign(assigns, :name, name)

    ~H"""
    <span class="text-body-md text-on-surface-strong">The {@name} reference database</span>
    """
  end

  defp affected(%{affected: {:artist, id}} = assigns) do
    assigns = assign(assigns, :id, id)

    ~H"""
    <span class="text-body-md text-on-surface-strong">
      The MusicBrainz artist <span class="font-mono text-body-sm">{@id}</span>
    </span>
    """
  end

  defp affected(%{affected: {:gone, _res}} = assigns) do
    ~H"""
    <span class="text-body-md text-on-surface-muted">Something the library no longer holds</span>
    """
  end

  attr :finding, :map, required: true
  attr :affects, :list, required: true
  attr :holdings, :map, required: true

  defp finding(assigns) do
    ~H"""
    <div class={[
      "flex flex-wrap items-start gap-3 py-3",
      "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]}>
      <span class="flex min-w-0 grow flex-col gap-1">
        <span class="font-mono text-caption text-on-surface-muted">
          {Calendar.strftime(@finding.recorded_at, "%-d %B %Y, %H:%M")}
        </span>

        <span :for={affected <- @affects}>
          <.affected affected={affected} holdings={@holdings} />
        </span>

        <.lengths :if={played_through?(@finding)} detail={@finding.detail} />
        <.bytes_shown :if={examined_bytes(@finding)} bytes={examined_bytes(@finding)} />

        <dl :if={detail_beside(@finding) != %{}} class="flex flex-col gap-0.5">
          <div :for={{key, value} <- Enum.sort(detail_beside(@finding))} class="flex gap-2">
            <dt class="shrink-0 text-caption text-on-surface-muted">{key}</dt>
            <dd class="min-w-0 whitespace-pre-wrap break-words text-caption text-on-surface-strong">
              {said(value)}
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

  # What playing a recording through found ([spec-04] §5.4): the two lengths, where its sound
  # is if the file does not lead to it, what its bytes show, and what the decoder complained
  # of.
  @played_through ~w(recording_cut_short recording_partly_unwritten recording_sound_misplaced)

  defp played_through?(%Finding{kind: kind}), do: kind in @played_through

  # These kinds carry what their file's bytes show under `bytes`. Others carry a count of
  # bytes under the same name, which is said with the rest of the detail.
  defp examined_bytes(%Finding{kind: kind, detail: detail})
       when kind == "undecodable" or kind in @played_through,
       do: detail["bytes"]

  defp examined_bytes(%Finding{}), do: nil

  # The detail nothing else on the card says.
  defp detail_beside(%Finding{kind: "undecodable", detail: detail}),
    do: Map.delete(detail, "bytes")

  defp detail_beside(%Finding{kind: kind}) when kind in @played_through, do: %{}

  defp detail_beside(%Finding{kind: @numbered_by_name, detail: detail}),
    do: %{"File name says" => Words.capitalized(episode_named(detail))}

  defp detail_beside(%Finding{detail: detail}), do: detail

  attr :detail, :map, required: true

  defp lengths(assigns) do
    ~H"""
    <dl data-lengths class="flex flex-col gap-0.5">
      <div :for={{term, value} <- length_facts(@detail)} class="flex gap-2">
        <dt class="shrink-0 text-caption text-on-surface-muted">{term}</dt>
        <dd class="min-w-0 whitespace-pre-line break-words text-caption text-on-surface-strong">
          {value}
        </dd>
      </div>
    </dl>
    """
  end

  defp length_facts(%{"decoded_ms" => plays} = detail) do
    states =
      case detail["stated_ms"] do
        nil -> "The file does not say"
        stated -> Medium.clock(stated)
      end

    said = if detail["said"], do: [{"ffmpeg said", detail["said"]}], else: []

    [{"Length stated", states}, {"Length played", Medium.clock(plays)}] ++
      sound_found(detail) ++ said
  end

  defp sound_found(%{"sound_from" => from, "sound_ms" => length}),
    do: [{"Sound found", "#{Medium.clock(length)}, after the first #{Words.figures(from)} bytes"}]

  defp sound_found(_where_the_file_says), do: []

  attr :bytes, :map, required: true

  # What a file shows in its own bytes ([spec-04] §9).
  defp bytes_shown(assigns) do
    ~H"""
    <dl data-bytes class="flex flex-col gap-0.5">
      <div :for={{term, value} <- byte_facts(@bytes)} class="flex gap-2">
        <dt class="shrink-0 text-caption text-on-surface-muted">{term}</dt>
        <dd class="min-w-0 break-words text-caption text-on-surface-strong">{value}</dd>
      </div>
    </dl>
    """
  end

  defp byte_facts(%{"size" => 0}), do: [{"Size", "The file is empty"}]

  defp byte_facts(%{"size" => size, "empty" => empty} = bytes) do
    empty_stretches =
      if empty > 0,
        do: [
          {"Empty",
           "#{Words.figures(empty)} bytes (#{share(empty, size)}) are in stretches of nothing but zeros"}
        ],
        else: []

    [
      {"Contents", bytes["format"] || "Not a format that is recognized"},
      {"Size", "#{Words.figures(size)} bytes"}
    ] ++
      empty_stretches ++
      [{"Data", data_extent(bytes)}, {"First bytes", spaced(bytes["begins"])}]
  end

  defp data_extent(%{"data_from" => nil}), do: "None: every byte is zero"

  defp data_extent(%{"data_from" => 0, "data_to" => size, "size" => size}),
    do: "From start to end"

  defp data_extent(%{"data_from" => from, "data_to" => size, "size" => size}),
    do: "After #{zeros(from)}, to the end"

  defp data_extent(%{"data_from" => 0, "data_to" => to, "size" => size}),
    do: "From the start, with #{zeros(size - to)} at the end"

  defp data_extent(%{"data_from" => from, "data_to" => to, "size" => size}),
    do: "After #{zeros(from)}, with #{zeros(size - to)} at the end"

  defp zeros(1), do: "one zero byte"
  defp zeros(count), do: "#{Words.figures(count)} zero bytes"

  defp share(part, whole) do
    case round(100 * part / whole) do
      0 -> "under 1%"
      100 when part < whole -> "over 99%"
      percent -> "#{percent}%"
    end
  end

  defp spaced(hex), do: String.replace(hex, ~r/..(?=.)/, "\\0 ")

  defp said(value) when is_list(value), do: Enum.map_join(value, ", ", &said/1)
  defp said(value) when is_binary(value), do: value
  defp said(value), do: inspect(value)
end
