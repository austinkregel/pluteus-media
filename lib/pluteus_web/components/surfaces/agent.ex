defmodule PluteusWeb.Surfaces.Agent do
  @moduledoc """
  An agent's page ([spec-10] §8.4): an artist, a person or a group, and the body of work
  the household holds of theirs.

  The bands in their order — what kind of agent this is and by which names, Play and
  Shuffle across everything that plays, the photograph's place, the facts of the whole
  body of work, the holdings grouped by what each is, the holdings beside them, and what
  the household has written
  — with the photograph placed beside the first three by the grid rather than by the
  document, so a reader meets the name before the picture.

  Each holding links to the surface it is presented on, and says on itself what the
  household knows of its bytes (§16.2) and whether it is what is playing, so neither has
  to be found by opening it.
  """

  use PluteusWeb, :html

  alias Pluteus.Agents.Page
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Chrome
  alias PluteusWeb.Deciding
  alias PluteusWeb.Members
  alias PluteusWeb.Picture
  alias PluteusWeb.Words

  attr :name, :string, required: true
  attr :page, :map, required: true
  attr :order, :atom, required: true, values: [:oldest, :newest]
  attr :naming, :boolean, required: true
  attr :named, :any, required: true
  attr :writing, :boolean, required: true

  attr :same_agent, :map,
    default: nil,
    doc: "the finder raising a pair, with what was typed and what it offers, where it is open"

  attr :decisions, :list,
    default: [],
    doc: "each decision that this agent and another are one, as its card says it"

  attr :deciding, :map, default: %{}, doc: "the panels open on those decisions"
  attr :cards, :map, default: %{}, doc: "the cards the open panels decide"
  attr :decided, :map, default: nil, doc: "what a decision just made said"
  attr :principal_name, :string, default: nil

  def page(assigns) do
    ~H"""
    <div id="agent" class="flex w-full flex-1 flex-col gap-8 px-4 py-6 sm:px-10 sm:py-8">
      <div class={[
        "grid gap-x-8 gap-y-4",
        "[grid-template-areas:'identity'_'medium'_'action'_'facts']",
        "sm:grid-cols-[10rem_minmax(0,1fr)]",
        "sm:[grid-template-areas:'medium_identity'_'medium_action'_'medium_facts']"
      ]}>
        <.identity
          name={@name}
          page={@page}
          naming={@naming}
          named={@named}
          decisions={@decisions}
          deciding={@deciding}
          cards={@cards}
          decided={@decided}
          principal_name={@principal_name}
        />
        <.action page={@page} name={@name} same_agent={@same_agent} />
        <.photograph />
        <.facts page={@page} />
      </div>

      <.holdings :for={group <- @page.groups} group={group} order={@order} />

      <.connections connections={@page.connections} kind={@page.kind} />

      <.notes notes={@page.notes} kind={@page.kind} writing={@writing} />
    </div>
    """
  end

  # §8.4's band 1: what kind of agent, the name, every other name it carries, and where
  # the name it is headed by came from, correctable where it is shown (§15.1).
  attr :name, :string, required: true
  attr :page, :map, required: true
  attr :naming, :boolean, required: true
  attr :named, :any, required: true
  attr :decisions, :list, required: true
  attr :deciding, :map, required: true
  attr :cards, :map, required: true
  attr :decided, :map, default: nil
  attr :principal_name, :string, default: nil

  defp identity(assigns) do
    ~H"""
    <div class="flex min-w-0 flex-col gap-2 [grid-area:identity]">
      <span class="flex items-center gap-2 text-body-md text-on-surface-muted">
        <.icon name="hero-user-mini" />
        {kind_word(@page.kind)}
      </span>

      <h1 id="agent-name" dir="auto" class="text-title-lg font-medium text-on-surface-strong">
        {@name}
      </h1>

      <div :if={@page.names.also != []} id="agent-also" class="flex flex-wrap items-center gap-2">
        <span class="text-body-sm text-on-surface-muted">Also known as</span>
        <span
          :for={also <- @page.names.also}
          dir="auto"
          class={[
            "rounded-sm bg-surface-raised px-2 py-1 font-mono text-caption text-on-surface-strong",
            "border-[length:var(--sys-border-width-hairline)] border-border-strong"
          ]}
        >
          {also}
        </span>
      </div>

      <div class="flex flex-wrap items-center gap-x-3 gap-y-2">
        <span id="agent-name-from" class="text-body-sm text-on-surface-muted">
          {if @page.names.local?,
            do: "The name the household gave",
            else: "Name as the files credit it"}
        </span>
        <.button
          :if={!@naming}
          type="button"
          id="agent-not-right"
          phx-click="name-it"
          aria-label={"Not right? Give #{Words.isolated(@name)} the name it should have"}
          variant="subtle"
          class="shrink-0"
        >
          Not right?
        </.button>
        <span :if={@page.narrowed_by} id="agent-narrowed" class="text-body-sm text-on-surface-muted">
          Narrowed to {String.downcase(kind_word(@page.kind))} by {@page.narrowed_by}
        </span>
      </div>

      <.form
        :if={@naming}
        for={%{}}
        as={:naming}
        id="agent-naming"
        phx-submit="rename"
        class="flex flex-wrap items-end gap-3"
      >
        <label class="flex min-w-0 grow flex-col gap-1 text-body-sm text-on-surface-muted">
          The name this should have
          <input
            type="text"
            name="name"
            value={@name}
            required
            phx-mounted={JS.focus()}
            dir="auto"
            class={[
              "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
              "border-[length:var(--sys-border-width-component)] border-border-strong"
            ]}
          />
        </label>
        <.button type="submit" id="agent-name-it" variant="strong">
          Name it
        </.button>
        <.button type="button" id="agent-keep-name" phx-click="leave-name" variant="bare">
          Keep the name it has
        </.button>
      </.form>

      <p :if={@named} id="agent-named" class="text-body-sm text-on-surface-muted">{@named}</p>

      <%!-- spec-03 §8.3: a decision that two records are one agent is a fact about this
            one, changed where it is shown ([spec-10] §15.4). --%>
      <div
        :for={card <- @decisions}
        id={"agent-decided-#{card.id}"}
        class="flex flex-col gap-2"
      >
        <div class="flex flex-wrap items-center gap-x-3 gap-y-2">
          <span class="text-body-sm text-on-surface-muted">{card.said}</span>
          <.button
            type="button"
            id={"decide-how-#{card.id}"}
            phx-click="decide-how"
            phx-value-id={card.id}
            aria-expanded={to_string(Map.has_key?(@deciding, card.id))}
            aria-controls={"deciding-#{card.id}"}
            aria-label={
              "Not right? Change whether #{Words.isolated(@name)} is one with the other #{card.words.noun}"
            }
            variant="subtle"
            class="shrink-0"
          >
            Not right?
          </.button>
        </div>

        <Deciding.panel
          :if={@deciding[card.id]}
          card={Map.fetch!(@cards, card.id)}
          deciding={@deciding[card.id]}
          principal_name={@principal_name}
        />
      </div>

      <p :if={@decided} id="agent-decision-said" class="text-body-sm text-on-surface-muted">
        {@decided.said}
      </p>
    </div>
    """
  end

  @doc """
  The word an agent's kind is said by.

  A clause per agent kind spec-01 §3.1 names and no catch-all, so a kind the catalogue
  gains reaches a person in words rather than as the model's own atom.
  """
  @spec kind_word(:artist | :person | :collective_agent) :: String.t()
  def kind_word(:artist), do: "Artist"
  def kind_word(:person), do: "Person"
  def kind_word(:collective_agent), do: "Group"

  # §8.4's band 2: everything of theirs that plays, from the oldest, or all of it shuffled,
  # where anything of theirs plays (§17.2); and the way to say this record and another are
  # one agent, which every agent has.
  attr :page, :map, required: true
  attr :name, :string, required: true
  attr :same_agent, :map, default: nil

  defp action(assigns) do
    assigns =
      assigns
      |> assign(:plays?, Page.playable(assigns.page) != [])
      |> assign(:noun, assigns.page.kind |> kind_word() |> String.downcase())

    ~H"""
    <div class="flex min-w-0 flex-col gap-3 [grid-area:action]">
      <div class="flex flex-wrap items-center gap-3">
        <button
          :if={@plays?}
          type="button"
          id="agent-play"
          phx-click="agent-play"
          class={[
            "inline-flex min-h-target-touch items-center gap-2 rounded-md px-6",
            "bg-class-audio text-body-md text-on-class forced-color-adjust-none"
          ]}
        >
          <.icon name="hero-play-mini" /> Play
        </button>
        <.button
          :if={@plays?}
          type="button"
          id="agent-shuffle"
          phx-click="agent-shuffle"
          variant="subtle"
        >
          <.icon name="shuffle-mini" /> Shuffle
        </.button>
        <.button
          type="button"
          id="agent-same"
          phx-click="same-agent"
          aria-expanded={to_string(@same_agent != nil)}
          aria-controls="same-agent"
          variant="subtle"
        >
          <.icon name="hero-square-2-stack-mini" /> Same {@noun} as…
        </.button>
      </div>

      <.same_agent :if={@same_agent} same_agent={@same_agent} name={@name} noun={@noun} />
    </div>
    """
  end

  # The finder: each offer raises the pair and opens its card on the findings surface,
  # where which name the one agent keeps is decided. Nothing is joined from here.
  attr :same_agent, :map, required: true
  attr :name, :string, required: true
  attr :noun, :string, required: true

  defp same_agent(assigns) do
    ~H"""
    <%!-- The house `Finder`: the arrows move between the field and what it found, Escape
          goes back to the field, and while the field holds text the offers were not found
          for, they are inert and the line beneath says it is looking. --%>
    <div
      id="same-agent"
      phx-hook="Finder"
      class={[
        "flex min-w-0 max-w-measure flex-col gap-3 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-component)] border-border-strong"
      ]}
    >
      <.form
        for={%{}}
        as={:finding}
        id="same-agent-form"
        phx-change="same-agent-find"
        phx-submit="same-agent-find"
        class="flex flex-col gap-2"
      >
        <label for="same-agent-find" class="text-body-md font-medium text-on-surface-strong">
          Which {@noun} is the same as <bdi>{@name}</bdi>?
        </label>
        <input
          id="same-agent-find"
          type="search"
          name="typed"
          value={@same_agent.typed}
          data-found={@same_agent.found}
          aria-describedby="same-agent-found"
          autocomplete="off"
          phx-debounce="200"
          phx-mounted={JS.focus()}
          dir="auto"
          class={[
            "min-h-target-touch w-full rounded-md bg-fill-subtle px-4 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}
        />
        <span id="same-agent-found" class="text-body-sm text-on-surface-muted">
          <span data-found-words>{@same_agent.said}</span>
          <span data-looking hidden>Looking for who is known by that…</span>
        </span>
      </.form>

      <ul
        :if={@same_agent.offers != []}
        id="same-agent-offers"
        data-offers
        aria-label="Who is known by that"
        class={[
          "flex flex-col gap-0.5 rounded-lg bg-surface-overlay p-1",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "aria-busy:opacity-60"
        ]}
      >
        <li :for={offer <- @same_agent.offers}>
          <button
            type="button"
            id={"same-agent-offer-#{offer.id}"}
            data-offer
            phx-click="same-agent-raise"
            phx-value-id={offer.id}
            disabled={offer.refused != nil}
            aria-describedby={"same-agent-offer-#{offer.id}-said"}
            class={[
              "flex min-h-target-touch w-full min-w-0 flex-col gap-0.5 rounded-md px-3 py-2 text-start",
              "hover:bg-fill-subtle-strong disabled:pointer-events-none"
            ]}
          >
            <bdi class={[
              "break-words text-body-md",
              if(offer.refused, do: "text-on-surface-muted", else: "text-on-surface-strong")
            ]}>
              {offer.name}
            </bdi>
            <span
              id={"same-agent-offer-#{offer.id}-said"}
              class="break-words text-body-sm text-on-surface-muted"
            >
              {offer.refused || "Credited on #{offer.credited} · #{offer.origin}"}
            </span>
          </button>
        </li>
      </ul>

      <div class="flex flex-wrap items-center gap-3">
        <p class="grow text-body-sm text-on-surface-muted">
          Choosing one raises the pair on Findings, where you decide which name the one {@noun} keeps. Nothing is joined from here.
        </p>
        <.button
          type="button"
          id="same-agent-cancel"
          phx-click={JS.push("same-agent") |> JS.focus(to: "#agent-same")}
          variant="bare"
        >
          Cancel
        </.button>
      </div>
    </div>
    """
  end

  # §8.4's band 3. Nothing the deployment runs looks for a photograph of an agent, so the
  # place says so in words (§5.3) rather than standing empty.
  defp photograph(assigns) do
    ~H"""
    <div
      id="agent-photograph"
      class={[
        "flex aspect-square w-40 flex-col items-center justify-center gap-2 rounded-md p-3 [grid-area:medium]",
        "border-[length:var(--sys-border-width-hairline)] border-border-strong bg-surface-raised",
        "text-on-surface-muted"
      ]}
    >
      <.icon name="state-not-yet-examined" />
      <span class="text-center text-caption">No photograph yet examined</span>
    </div>
    """
  end

  # §8.4's band 4 for a body of work: how many of each kind, the years it spans, how long
  # it all runs, and what the household does not know to be intact (§16.2, §16.3).
  attr :page, :map, required: true

  defp facts(assigns) do
    assigns = assign(assigns, :facts, assigns.page.facts)

    ~H"""
    <div class="flex flex-col gap-2 [grid-area:facts]">
      <dl id="agent-facts" class="grid grid-cols-2 gap-4 sm:grid-cols-4">
        <div :for={{counted, count} <- @facts.counts} class="flex flex-col gap-1">
          <dt class="text-body-sm text-on-surface-muted">{String.capitalize(counted)}</dt>
          <dd class="text-title-sm font-medium text-on-surface-strong">{count}</dd>
        </div>
        <div class="flex flex-col gap-1">
          <dt class="text-body-sm text-on-surface-muted">Span</dt>
          <dd
            :if={@facts.span}
            id="agent-span"
            class="text-title-sm font-medium text-on-surface-strong"
          >
            {spanned(@facts.span)}
          </dd>
          <dd :if={!@facts.span} id="agent-span" class="text-body-md">
            <Absence.statement state="unknown" />
          </dd>
        </div>
        <div class="flex flex-col gap-1">
          <dt class="text-body-sm text-on-surface-muted">Running time</dt>
          <dd
            :if={@facts.running_ms > 0}
            id="agent-running"
            class="text-title-sm font-medium text-on-surface-strong"
          >
            <span aria-label={running_words(@facts.running_ms)}>{running(@facts.running_ms)}</span>
            <span
              :if={@facts.unmeasured > 0}
              class="block text-body-sm font-normal text-on-surface-muted"
            >
              and {@facts.unmeasured} not yet measured
            </span>
          </dd>
          <dd :if={@facts.running_ms == 0} id="agent-running" class="text-body-md">
            <Absence.statement state="not_yet_examined" />
          </dd>
        </div>
        <div class="flex flex-col gap-1">
          <dt class="text-body-sm text-on-surface-muted">Integrity</dt>
          <dd id="agent-integrity">
            <.integrity holdings={@facts.not_known_intact} />
          </dd>
        </div>
      </dl>
      <p
        :if={@facts.not_known_intact != []}
        id="agent-integrity-of"
        class="text-body-sm text-on-surface-muted"
      >
        {@facts.not_known_intact |> Enum.map(& &1.name) |> in_words()}
      </p>
    </div>
    """
  end

  attr :holdings, :list, required: true

  defp integrity(%{holdings: []} = assigns) do
    ~H"""
    <span class="inline-flex items-center gap-1 rounded-full bg-status-success px-3 py-1 text-body-sm text-on-status-success forced-color-adjust-none">
      <.icon name="hero-shield-check-micro" /> All verified
    </span>
    """
  end

  defp integrity(assigns) do
    assigns =
      assign(assigns, :damaged, Enum.count(assigns.holdings, &(&1.standing.state != :unverified)))

    ~H"""
    <span class="flex flex-wrap gap-2">
      <span
        :if={length(@holdings) > @damaged}
        class={[
          "inline-flex items-center gap-1 rounded-full px-3 py-1 text-body-sm text-on-surface-strong",
          "border-[length:var(--sys-border-width-hairline)] border-border-strong"
        ]}
      >
        <.icon name="integrity-overdue-micro" /> {length(@holdings) - @damaged} unverified
      </span>
      <.link
        :if={@damaged > 0}
        navigate={~p"/findings"}
        class="inline-flex min-h-target-touch items-center gap-1 rounded-full bg-status-error px-3 text-body-sm text-on-status-error forced-color-adjust-none"
      >
        <.icon name="hero-exclamation-circle-micro" /> {@damaged} damaged
      </.link>
    </span>
    """
  end

  # §8.4's band 5: one grid per kind of holding, each holding a door to the surface it is
  # presented on.
  attr :group, :map, required: true
  attr :order, :atom, required: true

  defp holdings(assigns) do
    assigns =
      assign(assigns,
        id: "agent-#{slug(assigns.group.counted)}",
        shown: ordered(assigns.group.holdings, assigns.order)
      )

    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-heading"} class="flex flex-col gap-4">
      <div class={[
        "flex flex-wrap items-center gap-3 pb-3",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <h2 id={"#{@id}-heading"} class="text-title-md font-medium text-on-surface-strong">
          {String.capitalize(@group.counted)}
        </h2>
        <span class="text-body-sm text-on-surface-muted">
          {length(@group.holdings)}, {if @order == :oldest, do: "oldest first", else: "newest first"}
        </span>
        <span class="grow"></span>
        <.button type="button" id={"#{@id}-order"} phx-click="agent-order" variant="subtle">
          {if @order == :oldest, do: "Newest first", else: "Oldest first"}
        </.button>
      </div>

      <ul class="grid grid-cols-2 gap-4 sm:grid-cols-4 lg:grid-cols-6">
        <li :for={holding <- @shown}>
          <.holding holding={holding} />
        </li>
      </ul>
    </section>
    """
  end

  attr :holding, :map, required: true

  defp holding(assigns) do
    assigns =
      assign(
        assigns,
        :mark,
        assigns.holding.category && Surfaces.category_icon(assigns.holding.category)
      )

    ~H"""
    <.link
      id={"agent-holding-#{@holding.id}"}
      navigate={Members.path(%{work_id: @holding.id, category: @holding.category})}
      class="group flex flex-col gap-2"
    >
      <span class={[
        "relative flex aspect-square flex-col items-center justify-center gap-2 overflow-hidden rounded-md p-2",
        "border-[length:var(--sys-border-width-hairline)] bg-surface-raised group-hover:border-border-strong",
        if(@holding.playing?, do: "border-border-strong", else: "border-border-subtle")
      ]}>
        <Picture.picture src={
          @holding.cover && ~p"/manifestations/#{@holding.cover}/presentation/image-320"
        }>
          <span class="flex flex-col items-center gap-2">
            <.icon :if={@mark} name={@mark.glyph} class={Picture.hue(@mark.class)} />
            <.icon :if={!@mark} name="state-not-yet-examined" class="text-on-surface-muted" />
            <span class="flex items-center gap-1 text-caption text-on-surface-muted">
              <.icon name="state-not-held-micro" /> Cover art not held
            </span>
          </span>
        </Picture.picture>
        <.standing_badge :if={@holding.standing} standing={@holding.standing} />
      </span>

      <span dir="auto" class="text-body-sm text-on-surface-strong">
        {@holding.name}
      </span>
      <span
        :if={@holding.playing?}
        class="inline-flex items-center gap-1 text-caption text-on-surface-strong"
      >
        <.icon name="hero-play-micro" /> Playing
      </span>
      <span class="text-caption text-on-surface-muted">
        <span :if={@holding.date}>{@holding.year || @holding.date}</span>
        <Absence.statement :if={!@holding.date} state="unknown" />
      </span>
    </.link>
    """
  end

  # §16.3: a holding nobody knows to be intact says so on itself; a sound one carries
  # nothing, since a badge on every tile would make the exception invisible.
  attr :standing, :map, required: true

  defp standing_badge(%{standing: %{state: :verified}} = assigns), do: ~H""

  defp standing_badge(%{standing: %{state: :unverified}} = assigns) do
    ~H"""
    <span class={[
      "absolute start-2 top-2 inline-flex items-center gap-1 rounded-full bg-surface-base px-2 text-caption text-on-surface-strong",
      "border-[length:var(--sys-border-width-hairline)] border-border-strong"
    ]}>
      <.icon name="integrity-overdue-micro" /> Unverified
    </span>
    """
  end

  defp standing_badge(%{standing: %{state: state}} = assigns)
       when state in [:mismatched, :unreadable] do
    ~H"""
    <span class="absolute start-2 top-2 inline-flex items-center gap-1 rounded-full bg-status-error px-2 text-caption text-on-status-error forced-color-adjust-none">
      <.icon name="hero-exclamation-circle-micro" /> Damaged
    </span>
    """
  end

  # §8.4's band 6: a door to the holdings beside these ones, each saying how many others it
  # leads to. Absent where nothing is beside them.
  #
  # The other groups held are the groups MusicBrainz has narrowed an artist to, and an
  # artist nothing has narrowed is not known to be one. So on an artist the door is shown
  # shut, carrying why, rather than counting groups it cannot be said to be among.
  attr :connections, :list, required: true
  attr :kind, :atom, required: true

  defp connections(assigns) do
    ~H"""
    <section
      :if={@connections != [] or @kind == :artist}
      id="agent-connections"
      aria-labelledby="agent-connections-heading"
      class="flex flex-col gap-4"
    >
      <div class={[
        "flex items-center gap-3 pb-3",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <h2 id="agent-connections-heading" class="text-title-md font-medium text-on-surface-strong">
          Connections
        </h2>
      </div>
      <div class="flex flex-wrap gap-3">
        <.link
          :for={connection <- @connections}
          id={"agent-connection-#{connection.axis}"}
          navigate={Chrome.address(connection.query)}
          class={[
            "inline-flex min-h-target-touch items-center gap-2 rounded-sm px-4",
            "bg-fill-subtle hover:bg-fill-subtle-strong text-body-sm text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)]",
            "border-border-component hover:border-border-component-strong"
          ]}
        >
          <span class="text-on-surface-muted">{lead(connection.axis)}</span>
          <span>{shown(connection)}</span>
          <span class="text-on-surface-muted">
            · {connection.others} {plural(connection.others, "other")}
          </span>
        </.link>
        <span
          :if={@kind == :artist}
          id="agent-connection-groups"
          aria-disabled="true"
          class={[
            "inline-flex min-h-target-touch items-center gap-2 rounded-sm px-4",
            "border-[length:var(--sys-border-width-component)] border-dashed border-border-component",
            "text-body-sm text-on-surface-muted"
          ]}
        >
          <span>Other groups held</span>
          <span>· no artist yet narrowed to a group</span>
        </span>
      </div>
    </section>
    """
  end

  defp lead("year"), do: "Released in"
  defp lead("arrived"), do: "Arrived on"

  defp shown(%{axis: "year", value: year}), do: year

  defp shown(%{axis: "arrived", value: day}),
    do: Calendar.strftime(Date.from_iso8601!(day), "%-d %B %Y")

  # §8.4's band 7: what members of the household have written, attributed to who wrote it,
  # and the invitation to write where nothing has been.
  attr :notes, :list, required: true
  attr :kind, :atom, required: true
  attr :writing, :boolean, required: true

  defp notes(assigns) do
    assigns =
      assign(assigns, :subject, "A history of this #{String.downcase(kind_word(assigns.kind))}")

    ~H"""
    <section id="agent-notes" aria-labelledby="agent-notes-heading" class="flex flex-col gap-3">
      <h2 id="agent-notes-heading" class="sr-only">What has been written about this</h2>

      <article
        :for={note <- @notes}
        id={"agent-note-#{note.id}"}
        class={[
          "flex flex-col gap-2 rounded-md bg-surface-raised px-4 py-3",
          "border-[length:var(--sys-border-width-hairline)] border-border-strong"
        ]}
      >
        <p class="text-body-sm text-on-surface-muted">
          <span dir="auto" class="text-on-surface-strong">
            {note.by || "Someone with no name of their own"}
          </span>
          · {Calendar.strftime(note.at, "%-d %B %Y")} · written by a person
        </p>
        <p dir="auto" class="whitespace-pre-line text-body-md text-on-surface-strong">
          {said(note.body)}
        </p>
      </article>

      <div
        :if={!@writing}
        class={[
          "flex flex-wrap items-center gap-4 rounded-md bg-surface-raised px-6 py-3",
          "border-[length:var(--sys-border-width-hairline)] border-border-strong"
        ]}
      >
        <.icon :if={@notes == []} name="state-not-yet-examined" class="text-on-surface-muted" />
        <div class="flex grow flex-col gap-1">
          <span class="text-title-sm font-medium text-on-surface-strong">{@subject}</span>
          <span :if={@notes == []} class="text-body-md text-on-surface-muted">
            {Absence.words("not_yet_examined") |> String.capitalize()}
          </span>
        </div>
        <.button
          type="button"
          id="agent-write"
          phx-click="write-it"
          aria-label={"Write one — #{String.downcase(@subject)}"}
          variant="strong"
          class="shrink-0"
        >
          Write one
        </.button>
      </div>

      <.form
        :if={@writing}
        for={%{}}
        as={:writing}
        id="agent-writing"
        phx-submit="write"
        class="flex flex-col gap-3"
      >
        <label class="flex flex-col gap-1 text-body-sm text-on-surface-muted">
          {@subject}
          <textarea
            name="text"
            rows="5"
            required
            phx-mounted={JS.focus()}
            dir="auto"
            class={[
              "rounded-md bg-fill-subtle px-3 py-2 text-body-md text-on-surface-strong",
              "border-[length:var(--sys-border-width-component)] border-border-strong"
            ]}
          ></textarea>
        </label>
        <div class="flex flex-wrap gap-3">
          <.button type="submit" id="agent-save-writing" variant="strong">
            Keep it
          </.button>
          <.button type="button" id="agent-leave-writing" phx-click="leave-writing" variant="bare">
            Leave it unwritten
          </.button>
        </div>
      </.form>
    </section>
    """
  end

  defp said(%{"text" => text}), do: text

  defp ordered(holdings, :oldest), do: holdings
  defp ordered(holdings, :newest), do: Page.newest_first(holdings)

  defp spanned({same, same}), do: "#{same}"
  defp spanned({from, to}), do: "#{from}–#{to}"

  # How long all of it runs, in the largest two units a person reads it in.
  defp running(ms) do
    minutes = div(ms, 60_000)
    {days, hours, rest} = {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)}

    cond do
      days > 0 -> "#{days}d #{hours}h"
      hours > 0 -> "#{hours}h #{rest}m"
      true -> "#{rest}m"
    end
  end

  defp running_words(ms) do
    minutes = div(ms, 60_000)
    {days, hours, rest} = {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)}

    cond do
      days > 0 -> "#{days} #{plural(days, "day")} #{hours} #{plural(hours, "hour")}"
      hours > 0 -> "#{hours} #{plural(hours, "hour")} #{rest} #{plural(rest, "minute")}"
      true -> "#{rest} #{plural(rest, "minute")}"
    end
  end

  defp plural(1, word), do: word
  defp plural(_many, word), do: word <> "s"

  defp in_words([one]), do: one
  defp in_words(names), do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names)

  defp slug(word), do: String.replace(word, " ", "-")
end
