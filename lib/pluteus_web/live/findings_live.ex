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

  alias Pluteus.Actor
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Design.Glyphs
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias PluteusWeb.Absence
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.Pairs

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_name, principal_name(socket.assigns.principal_id, profile))
     |> assign(:contexts, session["contexts"] || %{})
     |> assign(:transport, Interface.transport(session))
     |> assign(:announcement, "")
     |> assign(:states, vocabulary())
     |> assign(:deciding, %{})
     |> assign(:decided, nil)
     |> gathered()}
  end

  # §5.2's states with A.8.8's marker for each, assembled here because A.9.5 admits no
  # glyph name built in a template: a name assembled at render time is invisible to the
  # stylesheet's build and yields an element with no rule at all.
  #
  # *Held* leads, because the other seven are each a way of not being it.
  defp vocabulary do
    markers =
      Map.new(Glyphs.markers(), fn {state, _contour, _field, _mark} ->
        {String.replace(state, "-", "_"), "state-#{state}-mini"}
      end)

    [{"held", nil, "the value is there"}] ++
      for state <- Absence.states() do
        {String.replace(state, "_", " "), Map.fetch!(markers, state), Absence.words(state)}
      end
  end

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
  # own decision chosen for an equation, which is what a person saying it is not right is
  # disagreeing with. The name offered first is the half minted first, which is the one
  # matching keeps.
  def handle_event("decide-how", %{"id" => id}, socket) do
    card = card!(socket, id)
    [first, _second] = card.halves

    opened = %{kept: first.id, level: chosen(card)}
    principal = socket.assigns.principal_id

    {:noreply, update(socket, :deciding, &toggled(&1, id, card, opened, principal))}
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    _shown = card!(socket, id)

    {:noreply, update(socket, :deciding, &Map.delete(&1, id))}
  end

  # Deciding the two are not the same keeps no name, so the names are not asked for then
  # and the one chosen before stands for when another level is chosen again.
  def handle_event("deciding", %{"pair" => id} = params, socket) do
    card = card!(socket, id)
    opened = Map.fetch!(socket.assigns.deciding, id)
    kept = Map.get(params, "kept", opened.kept)
    _halves = Pairs.kept_and_other(card.halves, kept)
    level = params |> Map.get("level") |> offered_level!(card)

    levels =
      if kept == opened.kept,
        do: opened.levels,
        else: Pairs.levels(card, kept, socket.assigns.principal_id)

    {:noreply,
     update(
       socket,
       :deciding,
       &Map.put(&1, id, %{opened | kept: kept, level: level, levels: levels})
     )}
  end

  def handle_event("decide", %{"pair" => id, "level" => "distinct"}, socket) do
    card = card!(socket, id)
    :distinct = offered_level!("distinct", card)

    decided(socket, card, :distinct, nil, nil)
  end

  def handle_event("decide", %{"pair" => id, "kept" => kept, "level" => level}, socket) do
    card = card!(socket, id)
    {kept_half, other} = Pairs.kept_and_other(card.halves, kept)
    level = offered_level!(level, card)

    decided(socket, card, level, kept_half, other)
  end

  def handle_event("not-the-same", %{"id" => id}, socket) do
    card = card!(socket, id)

    decided(socket, card, :distinct, nil, nil)
  end

  defp decided(socket, card, level, kept, other) do
    principal = socket.assigns.principal_id
    equation = Enum.find(socket.assigns.equations, &(&1.card.id == card.id))

    Actor.as(principal, fn ->
      Repo.transaction(fn -> carried_out(card, level, kept, principal, equation) end)
    end)
    |> case do
      {:ok, _decided} ->
        notice = notice(card, level, kept, other)

        {:noreply,
         socket
         |> update(:deciding, &Map.delete(&1, card.id))
         |> gathered()
         |> assign(decided: notice, announcement: notice.said)}

      {:error, {:already_decided, _decision}} ->
        {:noreply,
         socket
         |> gathered()
         |> put_flash(:error, "Someone decided these while this page was open.")}
    end
  end

  # A pair nobody has decided is decided; an equation's decision is replaced, and its
  # report cleared with it, in the one transaction.
  defp carried_out(card, level, kept, principal, equation) do
    case decision(card.candidate.decision, card.id, level, kept, principal) do
      {:ok, decided} ->
        if equation, do: {:ok, _} = Ingest.clear_finding(equation.finding.id, principal)
        decided

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp decision(nil, id, :distinct, _kept, principal), do: Dedup.decide(id, :distinct, principal)

  defp decision(nil, id, level, kept, principal),
    do: Dedup.decide(id, level, principal, kept: kept.id)

  defp decision(_decided, id, :distinct, _kept, principal),
    do: Dedup.redecide(id, :distinct, principal)

  defp decision(_decided, id, level, kept, principal),
    do: Dedup.redecide(id, level, principal, kept: kept.id)

  # What a decision did, said once it is done: the card has left, and this says where to.
  defp notice(card, :distinct, _kept, _other) do
    [left, right] = card.halves

    %{
      said:
        "You decided #{left.label} and #{right.label} are not the same. " <>
          "Nothing will join them again unless someone decides otherwise.",
      at: nil,
      opened: nil
    }
  end

  defp notice(card, level, kept, other) do
    noun = Pairs.noun(card, level)

    %{
      said: "You decided #{other.label} is the same #{noun} as #{kept.label}.",
      at: kept.work_id && ~p"/works/#{kept.work_id}",
      opened: "Open the #{card.words.nouns.work}"
    }
  end

  defp toggled(deciding, id, card, opened, principal) do
    if Map.has_key?(deciding, id) do
      Map.delete(deciding, id)
    else
      Map.put(deciding, id, Map.put(opened, :levels, Pairs.levels(card, opened.kept, principal)))
    end
  end

  # An equation's own decision, which is what "Not right?" opens on.
  defp chosen(%{candidate: %Candidate{decision: nil}}), do: nil
  defp chosen(%{candidate: %Candidate{decision: decision}}), do: decision

  # A level is one the card offered, and nothing else: what is sent names it by the
  # registry's own word, read back against the list rather than turned into an atom.
  defp offered_level!(nil, _card), do: nil

  defp offered_level!("distinct", %{candidate: %Candidate{decision: decision}})
       when not is_nil(decision),
       do: :distinct

  defp offered_level!(level, _card) do
    Enum.find(Pairs.levels(), &(Atom.to_string(&1) == level)) ||
      raise ArgumentError, "#{inspect(level)} is not a level this surface offers"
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

  defp principal_name(principal_id, profile) do
    case Repo.get(Principal, principal_id) do
      %Principal{person_id: nil} -> nil
      %Principal{person_id: person_id} -> Resolution.resolve_many([person_id], profile)[person_id]
    end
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
    >
      <div id="findings" class="mx-auto w-full max-w-6xl px-4 py-8 sm:px-6 lg:px-10">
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
    |> capitalized()
    |> Kernel.<>(".")
  end

  defp counted(0, _one, _many), do: nil
  defp counted(1, one, _many), do: "one #{one}"
  defp counted(count, _one, many), do: "#{number(count)} #{many}"

  @numbers ~w(two three four five six seven eight nine ten eleven twelve)

  defp number(count) when count in 2..12, do: Enum.at(@numbers, count - 2)
  defp number(count), do: Integer.to_string(count)

  defp said_together([one]), do: one
  defp said_together([one, two]), do: "#{one}, and #{two}"
  defp said_together([one, two, three]), do: "#{one}, #{two}, and #{three}"

  defp capitalized(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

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
              <.icon :if={!@equation?} name="hero-square-2-stack" class="shrink-0" />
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
            aria-label={"Not right? Change what matching decided about #{List.first(@card.halves).name}"}
            variant="subtle"
            class="grow lg:w-34 lg:grow-0"
          >
            Not right?
          </.button>
        </div>
      </div>

      <.deciding
        :if={@deciding}
        card={@card}
        deciding={@deciding}
        equation?={@equation?}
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

  attr :card, :map, required: true
  attr :deciding, :map, required: true
  attr :equation?, :boolean, required: true
  attr :principal_name, :any, required: true

  # The levels, and the name that survives, in one form: changing either asks again what
  # each level would do, because which half is kept can change what a level admits.
  defp deciding(assigns) do
    ~H"""
    <form
      id={"deciding-#{@card.id}"}
      phx-change="deciding"
      phx-submit="decide"
      class={[
        "grid gap-8 pt-4 lg:grid-cols-[3fr_2fr]",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <input type="hidden" name="pair" value={@card.id} />

      <fieldset class="flex min-w-0 flex-col gap-1" aria-labelledby={"what-#{@card.id}"}>
        <h3 id={"what-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
          What are they?
        </h3>

        <.choice
          :for={level <- @deciding.levels}
          id={"level-#{@card.id}-#{level.level}"}
          name="level"
          value={level.level}
          checked={@deciding.level == level.level}
          disabled={Map.has_key?(level, :refused)}
          label={level.label}
          said={level[:said] || level.refused}
        />

        <.choice
          :if={@equation?}
          id={"level-#{@card.id}-distinct"}
          name="level"
          value={:distinct}
          checked={@deciding.level == :distinct}
          disabled={false}
          label="Not the same"
          said="The two are separated again, exactly as they were before matching joined them, and nothing joins them again unless someone decides otherwise."
        />
      </fieldset>

      <div class="flex flex-col gap-4">
        <fieldset
          :if={@deciding.level != :distinct}
          class="flex min-w-0 flex-col gap-1"
          aria-labelledby={"name-#{@card.id}"}
        >
          <h3 id={"name-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
            The {@card.words.nouns.work} is called
          </h3>

          <.choice
            :for={half <- @card.halves}
            id={"kept-#{@card.id}-#{half.id}"}
            name="kept"
            value={half.id}
            checked={@deciding.kept == half.id}
            disabled={false}
            label={half.name}
            said={"As #{half.label} names it"}
          />
        </fieldset>

        <div class="flex flex-col gap-2 sm:flex-row">
          <.button
            type="submit"
            id={"decide-#{@card.id}"}
            disabled={is_nil(@deciding.level)}
            aria-describedby={is_nil(@deciding.level) && "decide-why-#{@card.id}"}
            variant="strong"
            class="grow"
          >
            {decide_label(@deciding, @deciding.levels)}
          </.button>
          <.button
            type="button"
            id={"cancel-#{@card.id}"}
            phx-click="cancel"
            phx-value-id={@card.id}
            variant="bare"
            class="sm:w-28 sm:shrink-0"
          >
            Cancel
          </.button>
        </div>

        <p
          :if={is_nil(@deciding.level)}
          id={"decide-why-#{@card.id}"}
          class="text-body-sm text-on-surface-muted"
        >
          Choose what they are first.
        </p>

        <p class="text-body-sm text-on-surface-muted">
          {recorded_against(@principal_name)} The recycle bin holds what a decision empties for {Pairs.window_days()} days.
        </p>
      </div>
    </form>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :checked, :boolean, required: true
  attr :disabled, :boolean, required: true
  attr :label, :string, required: true
  attr :said, :string, required: true

  # A native radio carries its own state under forced colours; the engaged ground and the
  # strong left edge are the chosen one's alone.
  defp choice(assigns) do
    ~H"""
    <label
      for={@id}
      class={[
        "flex min-h-14 items-start gap-2 rounded-md py-2 pr-3",
        @checked &&
          "bg-fill-subtle-strong pl-3 border-l-[length:var(--sys-border-width-component)] border-border-strong",
        !@checked && "pl-[calc(var(--spacing)*3+var(--sys-border-width-component))]",
        if(@disabled, do: "cursor-not-allowed", else: "cursor-pointer")
      ]}
    >
      <input
        type="radio"
        id={@id}
        name={@name}
        value={@value}
        checked={@checked}
        disabled={@disabled}
        aria-describedby={"#{@id}-said"}
        class="mt-1 size-4 shrink-0 accent-[color:var(--sys-color-fill-solid)]"
      />
      <span class="flex grow flex-col gap-0.5">
        <span class={[
          "text-body-md",
          if(@disabled, do: "text-on-surface-muted", else: "text-on-surface-strong")
        ]}>
          {@label}
        </span>
        <span id={"#{@id}-said"} class="text-body-sm text-on-surface-muted">{@said}</span>
      </span>
    </label>
    """
  end

  defp decide_label(%{level: nil}, _levels), do: "Decide"
  defp decide_label(%{level: :distinct}, _levels), do: "Decide: not the same"

  defp decide_label(%{level: level}, levels) do
    %{label: label} = Enum.find(levels, &(&1.level == level))

    "Decide: " <> lowercased(label)
  end

  defp lowercased(<<first::utf8, rest::binary>>), do: String.downcase(<<first::utf8>>) <> rest

  defp recorded_against(nil), do: "Recorded against a principal with no person of its own."
  defp recorded_against(nomen), do: "Recorded against #{nomen.nomen_string}."

  # §5.2's eight states, with A.8.8's marker for each of the seven that has one. It is
  # here because this is the surface a person comes to when something is not as they
  # expected, and the difference between *nobody looked* and *a tool tried and could
  # not* is the difference between waiting and acting.
  #
  # *Held* carries no marker, which A.8.8 makes an invariant rather than a convention: a
  # reader cannot tell it from a state nobody computed, so the one that stands for
  # nobody having looked has a mark of its own.
  attr :states, :list, required: true

  defp vocabulary(assigns) do
    ~H"""
    <section id="findings-vocabulary" aria-labelledby="vocabulary-heading" class="mt-10">
      <h2 id="vocabulary-heading" class="mb-1 text-title-md font-medium text-on-surface-strong">
        What a surface can say about a value
      </h2>
      <p class="mb-3 text-body-sm text-on-surface-muted">
        Eight states, and no surface may render two of them alike.
      </p>

      <dl class="grid gap-x-6 gap-y-2 sm:grid-cols-2">
        <div :for={{state, glyph, words} <- @states} class="flex items-center gap-3 py-1">
          <dt class="flex w-40 shrink-0 items-center gap-2">
            <.icon :if={glyph} name={glyph} class="shrink-0 text-on-surface-muted" />
            <span
              :if={!glyph}
              aria-hidden="true"
              class="size-5 shrink-0 rounded-full bg-fill-subtle"
            >
            </span>
            <span class="truncate text-body-sm text-on-surface-strong">{state}</span>
          </dt>
          <dd class="text-body-sm text-on-surface-muted">{words}</dd>
        </div>
      </dl>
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
