defmodule PluteusWeb.FindingsLive do
  @moduledoc """
  What a stage could not do, or would not guess about ([spec-04] §9, [spec-10] §16.1), and
  the pairs of holdings nobody has decided (spec-03 §8.3).

  A finding is the household's rather than a principal's, so this is one list and every
  member sees the same one. Clearing is attributed to whoever cleared it.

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

  The other findings are grouped by what went wrong, because a pass that could not do one
  thing to two hundred files records two hundred findings of one shape, and a list of them
  in order would bury the other two.
  """

  use PluteusWeb, :surface

  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Design.Glyphs
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Repo
  alias PluteusWeb.Absence
  alias PluteusWeb.Chrome
  alias PluteusWeb.Deciding
  alias PluteusWeb.Interface
  alias PluteusWeb.Pairs
  alias PluteusWeb.Words

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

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

  # A pair raised from a selection arrives naming itself, and opens on its levels: the
  # person came here to decide it.
  @impl Phoenix.LiveView
  def handle_params(%{"pair" => id}, _uri, socket) do
    card = card!(socket, id)

    {:noreply,
     update(socket, :deciding, &Map.put(&1, id, Deciding.open(card, socket.assigns.principal_id)))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # §5.2's states in its two groups, each with A.8.8's marker, assembled here because A.9.5
  # admits no glyph name built in a template: a name assembled at render time is invisible
  # to the stylesheet's build and yields an element with no rule at all.
  #
  # *Held* leads, because the other seven are each a way of not being it, and carries no
  # marker (A.8.8).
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

  # An equation's report seen: the equation stands, and nothing more is asked about it.
  def handle_event("seen", %{"id" => id}, socket) do
    %{finding: finding} = equation!(socket, id)
    {:ok, _cleared} = Ingest.clear_finding(finding.id, socket.assigns.principal_id)

    {:noreply, socket |> gathered() |> assign(:announcement, "Cleared.")}
  end

  # The levels open with nothing chosen for a pair nobody has decided, and with matching's
  # own decision chosen for an equation (`PluteusWeb.Deciding.open/2`).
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

  # An equation's decision is replaced and its report cleared in the one transaction.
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

  # What a decision did, said once it is done: the card has left, and this says where to.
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

  defp equation!(socket, id) do
    Enum.find(socket.assigns.equations, &(&1.card.id == id)) ||
      raise ArgumentError, "#{id} is not an equation this surface shows"
  end

  defp gathered(socket) do
    profile = socket.assigns.profile
    {equated, findings} = Enum.split_with(Ingest.open_findings(), &(&1.kind == "equated"))
    pairs = Enum.map(Dedup.undecided(), &Pairs.card(&1, profile))

    equations =
      for %Finding{detail: %{"candidate" => candidate}} = finding <- equated do
        %{finding: finding, card: Pairs.card(Repo.get!(Candidate, candidate), profile)}
      end

    socket
    |> assign(:findings, findings)
    |> assign(:groups, grouped(findings))
    |> assign(:pairs, pairs)
    |> assign(:equations, equations)
    |> assign(:outstanding, length(findings) + length(equated) + length(pairs))
  end

  # Newest first within a group, and the fullest group first: what a person is being
  # asked to look at is whatever there is most of.
  defp grouped(findings) do
    findings
    |> Enum.group_by(&{&1.stage, &1.kind})
    |> Enum.map(fn {{stage, kind}, held} ->
      %{
        stage: stage,
        kind: kind,
        permanent?: Enum.all?(held, & &1.permanent),
        findings: Enum.sort_by(held, & &1.recorded_at, {:desc, DateTime}),
        count: length(held)
      }
    end)
    |> Enum.sort_by(& &1.count, :desc)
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
            {outstanding(@pairs, @equations, @findings)}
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
          <li :for={group <- @groups}>
            <.group group={group} />
          </li>
        </ul>

        <.vocabulary states={@states} />
      </div>
    </Chrome.shell>
    """
  end

  # The line beneath the heading says what the page holds, each kind counted in words.
  defp outstanding([], [], []), do: "Nothing is outstanding."

  defp outstanding(pairs, equations, findings) do
    [
      counted(length(pairs), "pair nobody has decided", "pairs nobody has decided"),
      counted(length(equations), "thing matching did", "things matching did"),
      counted(length(findings), "finding", "findings")
    ]
    |> Enum.reject(&is_nil/1)
    |> said_together()
    |> Words.capitalized()
    |> Kernel.<>(".")
  end

  defp counted(0, _one, _many), do: nil
  defp counted(1, one, _many), do: "one #{one}"
  defp counted(count, _one, many), do: "#{Words.number(count)} #{many}"

  # Each kind is a clause of its own, so they are set apart by commas before the last.
  defp said_together([one]), do: one
  defp said_together([one, two]), do: "#{one}, and #{two}"
  defp said_together([one, two, three]), do: "#{one}, #{two}, and #{three}"

  attr :card, :map, required: true
  attr :deciding, :map, default: nil
  attr :principal_name, :any, required: true

  # One card for a pair nobody has decided and for an equation matching made. Open, it
  # carries the strong edge, because it is where the page's one decision is being made.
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

  # §5.2's eight states, with A.8.8's marker for each of the seven that has one. It is
  # here because this is the surface a person comes to when something is not as they
  # expected, and the difference between *nobody looked* and *a tool tried and could
  # not* is the difference between waiting and acting.
  #
  # *Held* carries no marker, which A.8.8 makes an invariant rather than a convention: the
  # value being there is what every other state is measured against. Its row keeps the
  # marker's width empty, so the names stand in one column.
  attr :states, :list, required: true

  defp vocabulary(assigns) do
    ~H"""
    <section id="findings-vocabulary" aria-labelledby="vocabulary-heading" class="mt-10">
      <h2 id="vocabulary-heading" class="mb-1 text-title-md font-medium text-on-surface-strong">
        The eight states a value can be in
      </h2>
      <p class="mb-3 text-body-sm text-on-surface-muted">
        No surface may render two of them alike.
      </p>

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

  attr :group, :map, required: true

  defp group(assigns) do
    ~H"""
    <details
      id={"group-#{@group.kind}"}
      class={[
        "rounded-md",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <summary
        id={"group-#{@group.kind}-summary"}
        class="flex min-h-target-touch cursor-pointer list-none items-center gap-3 px-4 py-3"
      >
        <.icon name="hero-exclamation-triangle-mini" class="shrink-0 text-status-warning" />

        <span class="flex min-w-0 grow flex-col">
          <span class="truncate text-body-md text-on-surface-strong">{@group.kind}</span>
          <span class="text-caption text-on-surface-muted">
            {@group.stage} · {recurs(@group.permanent?)}
          </span>
        </span>

        <span class="shrink-0 font-mono text-caption text-on-surface-muted">{@group.count}</span>
      </summary>

      <ul class="flex flex-col">
        <li :for={finding <- @group.findings}>
          <.finding finding={finding} />
        </li>
      </ul>
    </details>
    """
  end

  attr :finding, :map, required: true

  defp finding(assigns) do
    ~H"""
    <div class={[
      "flex flex-wrap items-start gap-3 px-4 py-3",
      "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]}>
      <span class="flex min-w-0 grow flex-col gap-1">
        <span class="font-mono text-caption text-on-surface-muted">
          {Calendar.strftime(@finding.recorded_at, "%-d %B %Y, %H:%M")}
        </span>

        <dl :if={@finding.detail != %{}} class="flex flex-col gap-0.5">
          <div :for={{key, value} <- Enum.sort(@finding.detail)} class="flex gap-2">
            <dt class="shrink-0 text-caption text-on-surface-muted">{key}</dt>
            <dd class="min-w-0 truncate text-caption text-on-surface-strong">{said(value)}</dd>
          </div>
        </dl>

        <span :if={@finding.location} class="truncate text-caption text-on-surface-muted">
          {@finding.location}
        </span>

        <span :if={@finding.corpus} class="truncate text-caption text-on-surface-muted">
          The {@finding.corpus} corpus
        </span>
      </span>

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

  # A finding that will be recorded again by the next pass is a different thing to attend
  # to from one that stands until a person says otherwise.
  defp recurs(true), do: "stands until cleared"
  defp recurs(false), do: "recorded again by the next pass"

  defp said(value) when is_list(value), do: Enum.map_join(value, ", ", &said/1)
  defp said(value) when is_binary(value), do: value
  defp said(value), do: inspect(value)
end
