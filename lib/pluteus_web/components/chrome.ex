defmodule PluteusWeb.Chrome do
  @moduledoc """
  The chrome every rendered surface sits inside ([spec-10] §9.2, §14.1, §16.1).

  A component rather than a layout, for two reasons. `PluteusWeb.EntityLive` is
  `live_render`ed from a controller and sets no `:layout`, so a layout would not reach
  it; and the chrome carries live state — which mode is current, what the query is
  narrowed by, what is playing — that a static layout cannot be given.

  §9.2 puts the modes and the facets in one place because they are one mechanism: a mode
  resolves to a faceted surface, and narrowing it is choosing a facet value. So the rail
  holds the modes, the search §9.5 makes a surface of its own, the findings link §16.1
  requires on every surface, the third-party notices Annex A.8.1 puts in the interface,
  and the principal §14.1 requires every surface to state.

  The rail is a rail at 768px and above and a top bar with a tab bar below it under that,
  which is one responsive layout rather than two surfaces (§4.2). The transport is the
  floor under both.

  ## A control with no surface is disabled, not absent

  §17.3: "A control for an affordance that does not exist MUST be rendered disabled and
  MUST carry a description saying why. A captions control that is available and does
  nothing is a lie told by an interface."

  So a mode whose surface the deployment does not serve is rendered disabled and says
  what it would show. Removing it would leave the vocabulary of modes incomplete, and a
  person could not tell the interface holds a way of looking they cannot reach; leaving
  it live would make it a lie.
  """
  use PluteusWeb, :html

  alias Pluteus.Assets
  alias Pluteus.Browse.Query
  alias Pluteus.Dedup
  alias Pluteus.Ingest
  alias Pluteus.Surfaces.Registry, as: Surfaces

  # What a narrowing to an axis's absence carries, which the rail says in words.
  @none Pluteus.Browse.Entries.none()

  # Each glyph is the whole name of the drawing at the band the chrome renders it in.
  # A.9.5 admits no name assembled at a call site, because a class or a name built at run
  # time is invisible to the compiler and to the CSS build: the check that a glyph exists
  # is what `attr values:` gives, and it only reaches a literal.
  # The last element is the mode's own address, or nil where this deployment serves no
  # surface for it. A mode with no address is rendered disabled carrying the reason
  # rather than linking somewhere that would answer nothing.
  @modes [
    {"continue", "Continue", "hero-play-mini", "what you have not finished", "/continue"},
    {"recently_added", "Recently added", "hero-plus-mini", "what arrived most recently",
     "/recently-added"},
    {"people", "People", "hero-user-mini", "who made or appears in what you hold", "/people"},
    {"places", "Places", "hero-map-pin-mini", "where a holding was made", "/places"},
    {"time", "Time", "hero-clock-mini", "when a holding was made", "/time"},
    {"sets", "Sets", "hero-rectangle-stack-mini", "the groupings a holding belongs to", "/sets"},
    {"everything", "Everything", "hero-squares-2x2-mini", "the whole catalogue", "/everything"}
  ]

  @doc """
  §9.2's seven modes, each with the glyph and the noun it is named by, and its address
  where it has a surface.

  Not read from a registry: the vocabulary is §9.2's own table and a mode the
  deployment invented would be a mode no surface answers for.
  """
  @spec modes() :: [{String.t(), String.t(), String.t(), String.t(), String.t() | nil}]
  def modes, do: @modes

  @doc """
  Every mode that has a surface, with the address it answers at.

  What the router builds its routes from, so a mode reachable in the rail and nowhere
  else cannot exist: the link and the route are the same statement.
  """
  @spec addressed() :: [{String.t(), String.t()}]
  def addressed, do: for({mode, _noun, _glyph, _what, at} <- @modes, at != nil, do: {mode, at})

  # The four the tab bar carries across a phone, in the order it carries them.
  @across ~w(continue people everything time)

  @doc """
  The modes the tab bar carries below the rail's breakpoint: the four it carries across,
  in order, and the rest, which it carries behind More.

  Every one of them. §9.2 forbids anything being reachable in the rail and not here, and
  four of the seven fit across a phone at a width a thumb can take. The rest are one press
  away behind More rather than scrolled past the edge, where a mode is reachable only by
  knowing to look for it.
  """
  @spec tabs() :: {[tuple()], [tuple()]}
  def tabs do
    across = Enum.map(@across, fn slug -> Enum.find(@modes, &(elem(&1, 0) == slug)) end)

    {across, @modes -- across}
  end

  @doc """
  Wraps a surface in the chrome.

  The `Focus` hook sits on the outermost element rather than on the surface, because
  §17.7's walk to the nearest surviving sibling has to be able to cross between the
  chrome and the surface: a removable chip lives in the rail, so focus lost when one is
  removed would otherwise land on the body with nothing to restore it.

  The live region sits here for the same reason — one per document, rendered
  unconditionally and empty, so every surface has one and none has two.
  """
  attr :principal_name, :string,
    default: nil,
    doc: "the resolved name of the acting principal's person, or nil where it has none"

  attr :contexts, :map, required: true, doc: "the intent each stored modifier carries"
  attr :findings, :integer, required: true, doc: "how many findings the household has uncleared"
  attr :mode, :string, default: nil, doc: "the current mode, where a surface is one"
  attr :announcement, :string, default: "", doc: "what the live region currently says"

  attr :query, :any,
    default: nil,
    doc: "the browse query this surface is showing, where it is a browse surface"

  attr :labels, :map,
    default: %{},
    doc: "the name each identifier the query narrows by is known by, where it narrows by one"

  attr :socket, :map,
    required: true,
    doc: "the surface's socket, which the player is rendered into as a sticky child"

  attr :transport, :map,
    required: true,
    doc: "the session the player mounts from, which `PluteusWeb.Interface` builds"

  attr :carries_medium, :boolean,
    default: false,
    doc: "whether the surface holds a medium of its own, which the queue's player defers to"

  attr :page, :string,
    default: nil,
    doc:
      "the page the chrome links to that this surface is, other than a mode: " <>
        "\"findings\" or \"account\""

  attr :rail_collapsed, :boolean,
    default: false,
    doc:
      "whether the rail is down to its glyphs, which a surface opens collapsed and a person reopens"

  slot :inner_block, required: true

  def shell(assigns) do
    ~H"""
    <div id="shell" phx-hook="Focus" class="h-dvh overflow-hidden bg-surface-base flex flex-col">
      <div
        id="shell-announcement"
        role="status"
        aria-live="polite"
        class="sr-only"
      >
        {@announcement}
      </div>

      <div class="flex flex-1 min-h-0">
        <.rail
          principal_name={@principal_name}
          mode={@mode}
          query={@query}
          labels={@labels}
          contexts={@contexts}
          findings={@findings}
          collapsed={@rail_collapsed}
          collapsible={@carries_medium}
          page={@page}
        />

        <div class="flex flex-1 min-w-0 flex-col">
          <.top_bar
            principal_name={@principal_name}
            contexts={@contexts}
            findings={@findings}
            query={@query}
            page={@page}
          />

          <main id="surface" class="flex-1 min-w-0 overflow-y-auto">
            {render_slot(@inner_block)}
          </main>
        </div>
      </div>

      <%!-- The queue's own player, which every surface carries except one that holds a
            medium of its own: two media running at once is not something anybody asked
            for, and §12.3's controls must act on the medium in front of the person. --%>
      <%= if !@carries_medium do %>
        {live_render(@socket, PluteusWeb.TransportLive,
          id: "transport-live",
          session: @transport,
          sticky: true
        )}
      <% end %>

      <.tab_bar :if={!@carries_medium} mode={@mode} />
    </div>
    """
  end

  # The rail at 768px and above. Below it the same vocabulary is a top bar and a tab bar,
  # so nothing is reachable in one and not the other.
  attr :principal_name, :string, default: nil
  attr :mode, :string, default: nil
  attr :query, :any, default: nil
  attr :labels, :map, default: %{}
  attr :contexts, :map, required: true
  attr :findings, :integer, required: true

  attr :collapsed, :boolean,
    default: false,
    doc: "whether width belongs to the surface, which leaves the rail its glyphs alone"

  attr :collapsible, :boolean,
    default: false,
    doc: "whether this surface offers the choice at all"

  attr :page, :string, default: nil

  defp rail(assigns) do
    ~H"""
    <nav
      id="rail"
      aria-label="Modes and the current query"
      class={[
        "hidden md:flex shrink-0 flex-col overflow-y-auto",
        if(@collapsed, do: "w-16", else: "w-60"),
        "border-e-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <%!-- The deployment's name belongs to the wide rail. Collapsed, the square it
            stood in is where the way back to the wide one lives, because a surface that
            took the width has to hand it back from somewhere a person can see. --%>
      <div class={[
        "flex h-16 shrink-0 items-center gap-2",
        if(@collapsed, do: "justify-center px-2", else: "px-4")
      ]}>
        <span :if={!@collapsed} class="grow text-title-sm font-medium text-on-surface-strong">
          Pluteus
        </span>

        <button
          :if={@collapsible}
          type="button"
          id="rail-toggle"
          phx-click="rail-toggle"
          aria-expanded={to_string(!@collapsed)}
          aria-controls="rail"
          aria-label={
            if @collapsed, do: "Show the mode names", else: "Leave the width to the surface"
          }
          class={[
            "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
            "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong"
          ]}
        >
          <.icon name={if @collapsed, do: "hero-chevron-right-mini", else: "hero-chevron-left-mini"} />
        </button>
      </div>

      <.search collapsed={@collapsed} query={@query} />

      <div class={["flex flex-col gap-0.5", if(@collapsed, do: "items-center px-2", else: "px-3")]}>
        <.mode
          :for={{slug, noun, glyph, what, at} <- modes()}
          slug={slug}
          noun={noun}
          glyph={glyph}
          what={what}
          at={at}
          current={@mode == slug}
          collapsed={@collapsed}
        />
      </div>

      <.narrowed_by :if={!@collapsed} query={@query} labels={@labels} />

      <div class="grow"></div>

      <div class={[
        "flex flex-col gap-3 pb-4",
        if(@collapsed, do: "items-center px-2", else: "px-4")
      ]}>
        <.findings_link findings={@findings} collapsed={@collapsed} current={@page == "findings"} />
        <.page_link
          id="rail-account"
          to={~p"/account"}
          glyph="hero-user-circle-mini"
          noun="Account"
          current={@page == "account"}
          collapsed={@collapsed}
        />
        <%!-- Annex A.8.1 puts the glyph set's notice in the interface, and a corpus's terms
              may require its credit be shown where its data is used. --%>
        <.page_link
          id="rail-notices"
          to={~p"/notices"}
          glyph="hero-information-circle-mini"
          noun="Notices"
          collapsed={@collapsed}
        />
        <.contexts :if={!@collapsed} contexts={@contexts} at="rail" page={@page} />
        <.identity principal_name={@principal_name} collapsed={@collapsed} />
      </div>
    </nav>
    """
  end

  # The rail holds the current query and never the whole vocabulary, which is why the
  # chips are here and the facet groups are on the surface: what a person has chosen
  # belongs beside the modes, and what they could choose next belongs beside the results.
  #
  # Each active facet is removable on its own, so each chip carries the address of the
  # query without that one value — not without its axis, which would drop a second decade
  # a person meant to keep.
  attr :query, :any, default: nil
  attr :labels, :map, default: %{}

  defp narrowed_by(%{query: nil} = assigns), do: ~H""

  defp narrowed_by(assigns) do
    assigns = assign(assigns, :narrowings, Query.narrowings(assigns.query))

    ~H"""
    <div :if={@narrowings != [] or @query.term} class="flex flex-col gap-2 px-3 pt-6">
      <h2 class="text-title-md font-medium text-on-surface-strong">Narrowed by</h2>

      <%!-- §9.5: the term is one more narrowing, carried here with the rest. Removing it
            leaves the search for the mode it was searching, with the facets still on. --%>
      <button
        :if={@query.term}
        type="button"
        id="narrowed-term"
        phx-click="remove-term"
        aria-label={"Remove the search for #{PluteusWeb.Words.isolated(@query.term)}"}
        class={applied_chip()}
      >
        <.icon name="hero-magnifying-glass-micro" />
        <span class="grow truncate text-start">“<bdi>{@query.term}</bdi>”</span>
        <.icon name="hero-x-mark-micro" />
      </button>

      <%!-- A.9.3: a facet chip is a button, one per active facet, each removable alone. --%>
      <button
        :for={{axis, value} <- @narrowings}
        type="button"
        id={"narrowed-#{axis}-#{value}"}
        phx-click="remove-facet"
        phx-value-axis={axis}
        phx-value-choice={value}
        aria-label={"Remove the facet #{said_label(axis, value, @labels)}"}
        class={applied_chip()}
      >
        <.chip_glyph axis={axis} value={value} />
        <span class="grow text-start" dir={identified?(axis, value) && "auto"}>
          {label(axis, value, @labels)}
        </span>
        <.icon name="hero-x-mark-micro" />
      </button>
    </div>
    """
  end

  # A.4.3's pill: a facet already applied, at the full radius and the strong edge.
  defp applied_chip do
    [
      "min-h-target-touch flex items-center gap-2 rounded-full ps-4 pe-3",
      "border-[length:var(--sys-border-width-component)] border-border-strong",
      "bg-surface-overlay text-body-md text-on-surface-strong"
    ]
  end

  # A kind carries its category's glyph in its class hue, as its tile does, so the chip is
  # recognised as the same thing that was chosen.
  attr :axis, :string, required: true
  attr :value, :string, required: true

  defp chip_glyph(%{axis: "category"} = assigns) when assigns.value != @none do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.value))

    ~H"""
    <.icon name={micro(@mark.glyph)} class={["shrink-0", PluteusWeb.Picture.hue(@mark.class)]} />
    """
  end

  defp chip_glyph(assigns), do: ~H""

  # The registry names a kind's glyph at the 24 grid; a chip draws the 16.
  defp micro(glyph), do: glyph <> "-micro"

  @doc """
  The address a query is shown at: its mode's own, carrying the facets, or the search
  surface's where it carries a term.

  The one place a query becomes a link, so a count promising what a value would leave
  and the link that value follows are about the same query.
  """
  @spec address(Query.t()) :: String.t()
  def address(%Query{term: nil} = query) do
    {_slug, _noun, _glyph, _what, at} = Enum.find(@modes, &(elem(&1, 0) == query.mode))

    with_params(at, Query.to_params(query))
  end

  def address(%Query{} = query), do: searched_at(query)

  @doc """
  The search surface's address for a query, whether or not it carries a term yet: the
  mode it searches within and its facets come along either way (§9.5).
  """
  @spec searched_at(Query.t() | nil) :: String.t()
  def searched_at(nil), do: "/search"
  def searched_at(%Query{} = query), do: with_params("/search", Query.search_params(query))

  defp with_params(at, params) when params == %{}, do: at
  defp with_params(at, params), do: at <> "?" <> URI.encode_query(params)

  @doc """
  What a narrowing to an axis's absence is called: the holdings recording nothing on it.
  The one wording of each, so a rail chip, a band and a heading say the same thing.
  """
  @spec absent(String.t()) :: String.t()
  def absent("category"), do: "No kind recorded"
  def absent("decade"), do: "Undated"
  def absent("place"), do: "No place recorded"

  defp label(axis, @none, _labels), do: absent(axis)
  defp label("looked", "no", _labels), do: "Not looked at by you"

  # A category reaches a person as the noun they would use for the things it holds, the
  # one its tile is named by, never as the model's own spelling of it.
  defp label("category", value, _labels), do: Surfaces.category_icon(value).name

  # A day is carried as the address spells it and read as a person writes it.
  defp label("arrived", value, _labels) do
    "Arrived " <> Calendar.strftime(Date.from_iso8601!(value), "%-d %B %Y")
  end

  # An agent is carried as its identifier and reaches a person as the name it is known by,
  # which the surface resolved for every agent its query narrows by.
  defp label("person", value, labels), do: Map.fetch!(labels, value)
  defp label("place", value, labels), do: Map.fetch!(labels, value)

  defp label(_axis, value, _labels), do: value

  # A name the household gave, which may run in either direction, rather than words this
  # interface says.
  defp identified?(_axis, @none), do: false
  defp identified?(axis, _value), do: axis in ["person", "place"]

  # The label as a sentence carries it: a person's or a place's name isolated from the
  # words around it ([spec-10] §7), and a category, a year or a day as it is.
  defp said_label(axis, @none, _labels), do: absent(axis)

  defp said_label(axis, value, labels) when axis in ["person", "place"],
    do: PluteusWeb.Words.isolated(label(axis, value, labels))

  defp said_label(axis, value, labels), do: label(axis, value, labels)

  # §14.1: every surface states which principal it is acting as, continuously and
  # without being asked. The name is text rather than an initial, because a letter in a
  # disc is not a statement of who someone is.
  attr :principal_name, :string, default: nil
  attr :collapsed, :boolean, default: false

  def identity(%{collapsed: true} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id="identity-switch"
      aria-label={"Acting as #{said_who(@principal_name)}. Switch principal."}
      aria-describedby="identity-switch-why"
      class={[
        "min-h-target-touch min-w-target-touch flex items-center justify-center rounded-md",
        "bg-fill-subtle-strong px-1 text-caption text-on-surface-strong",
        "disabled:opacity-100"
      ]}
    >
      <span :if={@principal_name} class="truncate" id="identity-principal" dir="auto">
        {@principal_name}
      </span>
      <.icon :if={!@principal_name} name="hero-user-mini" />
      <p id="identity-switch-why" class="sr-only">
        Switching goes through the identity provider, and this deployment has no route to it.
      </p>
    </button>
    """
  end

  def identity(assigns) do
    ~H"""
    <div class={[
      "flex items-center gap-3 pt-4",
      "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]}>
      <%!-- §14.1's statement wraps rather than truncates: cut, it says nobody in particular. --%>
      <span
        id="identity-principal"
        class="min-w-0 grow break-words text-body-md text-on-surface-strong"
      >
        Acting as <bdi :if={@principal_name}>{@principal_name}</bdi>{if !@principal_name,
          do: who(nil)}
      </span>
      <button
        type="button"
        disabled
        id="identity-switch"
        aria-label={"Acting as #{said_who(@principal_name)}. Switch principal."}
        aria-describedby="identity-switch-why"
        class={[
          "shrink-0 min-h-target-touch min-w-target-touch flex items-center justify-center",
          "rounded-md text-on-surface-muted disabled:opacity-100"
        ]}
      >
        <.icon name="hero-chevron-up-down-mini" />
      </button>
      <p id="identity-switch-why" class="sr-only">
        Switching goes through the identity provider, and this deployment has no route to it.
      </p>
    </div>
    """
  end

  # Who the surface is acting as, in words, for every place that states it. A principal
  # with no person of its own has no name to resolve, and saying so is the statement §14.1
  # asks for; an empty one would read as a name that failed to load.
  defp who(nil), do: "a principal with no person of its own"
  defp who(principal_name), do: principal_name

  # The same, as a sentence composed in code carries it: the name isolated ([spec-10] §7).
  # A template places the name inside `<bdi>`, or alone in an element whose direction is
  # its own, since a name already isolated offers that element no letter to take a
  # direction from.
  defp said_who(nil), do: who(nil)
  defp said_who(principal_name), do: PluteusWeb.Words.isolated(principal_name)

  # §9.5 makes search its own surface, and none exists, so the field is disabled and says
  # so rather than reaching a browse results page, which criterion 52 forbids it sharing.
  # Collapsed, the field is the control it opens with: a surface that took the width still
  # has to carry every entry point the wide rail does, and one that disappeared with the
  # width would be reachable on a gateway and nowhere else.
  attr :collapsed, :boolean, default: false
  attr :query, :any, default: nil

  # Collapsed, the field is the way to it: the search surface opens with the field it
  # needs, carrying the selection this surface was showing.
  defp search(%{collapsed: true} = assigns) do
    ~H"""
    <div class="flex justify-center px-2 pb-4">
      <.link
        id="rail-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search every name a thing carries"
        class={[
          "min-h-target-touch min-w-target-touch flex items-center justify-center rounded-md",
          "bg-fill-subtle hover:bg-fill-subtle-strong text-on-surface-strong",
          "border-[length:var(--sys-border-width-component)]",
          "border-border-component hover:border-border-component-strong"
        ]}
      >
        <.icon name="hero-magnifying-glass-mini" />
      </.link>
    </div>
    """
  end

  # §9.5: a query is one more term over the current selection, so the form carries the
  # mode and the facets this surface is showing beside what is typed. Submitted, it is
  # answered on whichever surface drew it, by `PluteusWeb.Live.Search`.
  defp search(assigns) do
    ~H"""
    <form id="rail-search-form" role="search" phx-submit="search" class="px-4 pb-4">
      <label for="rail-search" class="sr-only">Search every name a thing carries</label>
      <div class="relative">
        <span class="pointer-events-none absolute start-3 top-1/2 -translate-y-1/2 text-on-surface-muted">
          <.icon name="hero-magnifying-glass-mini" />
        </span>
        <input
          id="rail-search"
          type="search"
          name="q"
          value={@query && @query.term}
          placeholder="Search"
          dir="auto"
          class={[
            "w-full min-h-target-touch rounded-md ps-10 pe-3 text-body-md",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "bg-fill-subtle text-on-surface-strong placeholder:text-on-surface-muted"
          ]}
        />
      </div>
      <input :for={{name, value} <- carried(@query)} type="hidden" name={name} value={value} />
    </form>
    """
  end

  # The selection a search from here is over: the mode and its facets, and not a term
  # already searched for, which the field itself carries.
  defp carried(nil), do: []
  defp carried(query), do: query |> Query.search(nil) |> Query.search_params() |> Enum.sort()

  attr :slug, :string, required: true
  attr :noun, :string, required: true
  attr :glyph, :string, required: true
  attr :what, :string, required: true
  attr :at, :string, default: nil
  attr :current, :boolean, required: true
  attr :collapsed, :boolean, default: false

  defp mode(%{at: nil} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"mode-#{@slug}"}
      aria-current={@current && "page"}
      aria-describedby={"mode-#{@slug}-why"}
      class={["w-full text-start", mode_face(@current, @collapsed), "disabled:opacity-100"]}
    >
      <.icon name={@glyph} />
      <span class={@collapsed && "sr-only"}>{@noun}</span>
    </button>
    <p id={"mode-#{@slug}-why"} class="sr-only">
      {@noun} shows {@what}. This deployment serves no surface for it.
    </p>
    """
  end

  # Every mode with an address is a route of the same live session, so reaching one is a
  # live navigation: forward authentication and §4.4's declaration were both answered on
  # the way in, and a page load here would stop what is playing.
  #
  # Returning to the current mode is a patch — it stays in this LiveView, which is how a
  # narrowing is cleared without stopping anything either.
  defp mode(%{current: true} = assigns) do
    ~H"""
    <.link id={"mode-#{@slug}"} patch={@at} aria-current="page" class={mode_face(true, @collapsed)}>
      <.icon name={@glyph} />
      <span class={@collapsed && "sr-only"}>{@noun}</span>
    </.link>
    """
  end

  defp mode(assigns) do
    ~H"""
    <.link
      id={"mode-#{@slug}"}
      navigate={@at}
      class={mode_face(false, @collapsed)}
      title={@collapsed && @noun}
    >
      <.icon name={@glyph} />
      <span class={@collapsed && "sr-only"}>{@noun}</span>
    </.link>
    """
  end

  # Collapsed, the word goes to the accessible name and the glyph carries the face. The
  # current mode's starting edge becomes an edge all round, since one component-width edge
  # on a 64px square is a mark nobody finds; the box is sized with its border, so the
  # glyph does not move.
  #
  # Only the current mode has an edge at all; the rest take its width as padding instead.
  # A transparent edge is still an edge under forced colours, where the system draws every
  # border in its own colour, so an edge on every mode would mark them all current (A.2.7).
  # The ground and the ink step are colour, and the system's for every mode alike there,
  # so the edge is what says which is current.
  defp mode_face(current, collapsed) do
    [
      "min-h-target-touch flex items-center rounded-md",
      "text-body-md text-on-surface-muted",
      collapsed && "w-16 justify-center",
      !collapsed && "gap-3 pe-3",
      current && collapsed &&
        [
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "bg-fill-subtle-strong text-on-surface-strong"
        ],
      current && !collapsed &&
        [
          "ps-3 border-s-[length:var(--sys-border-width-component)] border-border-strong",
          "bg-fill-subtle-strong text-on-surface-strong"
        ],
      !current && !collapsed && "ps-[calc(var(--spacing)*3+var(--sys-border-width-component))]"
    ]
  end

  @doc """
  What the findings link counts: every finding nobody has cleared, every pair of holdings
  nobody has decided, and every file a check found damaged, which are the things the
  findings surface asks a person to act on ([spec-10] §16.1). All are the household's, so
  the figure is the same on every surface and for every principal.

  A file nobody has checked within its interval is on that surface too, and not in this
  figure: a check ends it, which the schedule reaches whether or not anybody presses
  anything, and a household whose interval lapses for every file at once would see the
  figure become the size of the catalogue.
  """
  @spec outstanding() :: non_neg_integer()
  def outstanding,
    do: Ingest.open_finding_count() + Dedup.undecided_count() + length(Assets.findings())

  # The findings link is on every surface, carrying how many are uncleared. A finding is
  # the household's rather than a principal's, so the figure is nobody's consumption.
  attr :findings, :integer, required: true
  attr :collapsed, :boolean, default: false
  attr :current, :boolean, default: false

  # Marked current on the findings surface as a mode is on its own: the edge and
  # `aria-current`, which say where the person is to a reader that cannot see the page.
  defp findings_link(assigns) do
    ~H"""
    <.link
      id="rail-findings"
      navigate={~p"/findings"}
      aria-current={@current && "page"}
      title={@collapsed && "#{@findings} #{findings_said(@findings)}"}
      class={["relative", page_face(@current, @collapsed)]}
    >
      <.icon name="hero-exclamation-triangle-mini" class="text-status-warning" />

      <%!-- Collapsed, the number is carried on the glyph rather than beside it: how many
            there are is the thing that decides whether a person goes and looks, and a
            count only a pointer can reveal is a count nobody reads. --%>
      <span
        :if={@collapsed && @findings > 0}
        aria-hidden="true"
        class={[
          "absolute end-0 top-0 min-w-6 rounded-full px-1 text-center",
          "bg-status-warning text-caption text-on-status-warning forced-color-adjust-none"
        ]}
      >
        {@findings}
      </span>

      <span class={@collapsed && "sr-only"}>{@findings} {findings_said(@findings)}</span>
    </.link>
    """
  end

  defp findings_said(1), do: "finding"
  defp findings_said(_many), do: "findings"

  # A page the rail reaches that is not a mode. A live navigation, like every other link
  # here, so reaching it keeps what is playing.
  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :glyph, :string, required: true
  attr :noun, :string, required: true
  attr :current, :boolean, default: false
  attr :collapsed, :boolean, default: false

  defp page_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      aria-current={@current && "page"}
      title={@collapsed && @noun}
      class={page_face(@current, @collapsed)}
    >
      <.icon name={@glyph} />
      <span class={@collapsed && "sr-only"}>{@noun}</span>
    </.link>
    """
  end

  # A rail link that is not a mode. The current one's edge is drawn as a mode's is, and
  # the others take its width as padding.
  defp page_face(current, collapsed) do
    [
      "min-h-target-touch flex items-center rounded-md",
      "text-body-md text-on-surface-strong",
      "hover:bg-fill-subtle-strong",
      collapsed && "min-w-target-touch justify-center",
      current && collapsed &&
        "border-[length:var(--sys-border-width-component)] border-border-strong bg-fill-subtle-strong",
      !collapsed && "gap-3 pe-3",
      current && !collapsed &&
        "ps-3 border-s-[length:var(--sys-border-width-component)] border-border-strong bg-fill-subtle-strong",
      !current && !collapsed && "ps-[calc(var(--spacing)*3+var(--sys-border-width-component))]"
    ]
  end

  # Below the rail's breakpoint the principal still has to be stated (§14.1), so the top
  # bar carries it and the tab bar carries the modes.
  attr :principal_name, :string, default: nil
  attr :contexts, :map, required: true
  attr :findings, :integer, required: true
  attr :query, :any, default: nil
  attr :page, :string, default: nil

  defp top_bar(assigns) do
    ~H"""
    <div class={[
      "md:hidden flex items-center gap-3 px-4",
      "min-h-target-touch",
      "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle",
      "bg-surface-raised"
    ]}>
      <%!-- Stacked, so the name takes the width the words before it would, which at 320px
            is the difference between a name and a few letters of one; and wrapped rather
            than truncated, so what is left over is read on a second line. --%>
      <span id="top-bar-identity" class="flex min-w-0 grow flex-col">
        <span class="text-body-sm text-on-surface-muted">Acting as</span>
        <span
          id="top-bar-principal"
          dir="auto"
          class="break-words text-body-sm text-on-surface-strong"
        >
          {who(@principal_name)}
        </span>
      </span>
      <%!-- §9.5 makes search reachable from every mode, which below the rail's
            breakpoint means from here: the rail's field is not drawn at this width. --%>
      <.link
        id="top-bar-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search every name a thing carries"
        class="ms-auto min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center rounded-md text-on-surface-strong"
      >
        <.icon name="hero-magnifying-glass-mini" />
      </.link>
      <.link
        id="top-bar-findings"
        navigate={~p"/findings"}
        aria-current={@page == "findings" && "page"}
        class="min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center rounded-md text-on-surface-strong"
      >
        <.icon name="hero-exclamation-triangle-mini" class="text-status-warning" />
        <span class="sr-only">{@findings} {findings_said(@findings)}</span>
      </.link>
      <.contexts contexts={@contexts} at="top-bar" page={@page} />
    </div>
    """
  end

  # The rail carries this where there is one and the top bar below its breakpoint, so a
  # context is not a thing only a wide screen can choose.
  #
  # A disclosure rather than a button and a state: the press that chooses a context is
  # handled on the document, so a second copy of the group needs nothing of its own to
  # work. Collapsed, each place spends one row on it rather than the whole vocabulary.
  #
  # The top bar's also holds the way to the account and the notices, which the rail carries
  # beside the findings. The top bar has no width for controls of their own: the
  # principal's name is what one added there takes its width from, and §14.1 requires that
  # name be stated. And it is drawn on every surface, the player included, where the tab
  # bar is not.
  attr :contexts, :map, required: true
  attr :at, :string, required: true, values: ~w(rail top-bar)
  attr :page, :string, default: nil

  defp contexts(assigns) do
    ~H"""
    <details id={"contexts-#{@at}"} class={@at == "top-bar" && "relative shrink-0"}>
      <summary id={"contexts-#{@at}-summary"} class={summary_face(@at)}>
        <.icon name="hero-bars-3-mini" />
        <span :if={@at == "rail"}>Presentation</span>
        <span :if={@at == "top-bar"} class="sr-only">Presentation, account and notices</span>
      </summary>

      <div class={panel_face(@at)}>
        <Layouts.context_controls contexts={@contexts} at={@at} />

        <div :if={@at == "top-bar"} class="mt-3 -mx-3 flex flex-col">
          <.page_link
            id="top-bar-account"
            to={~p"/account"}
            glyph="hero-user-circle-mini"
            noun="Account"
            current={@page == "account"}
          />
          <.page_link
            id="top-bar-notices"
            to={~p"/notices"}
            glyph="hero-information-circle-mini"
            noun="Notices"
          />
        </div>
      </div>
    </details>
    """
  end

  defp summary_face("rail") do
    [
      "min-h-target-touch flex items-center gap-3 rounded-md px-3",
      "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong",
      "list-none [&::-webkit-details-marker]:hidden"
    ]
  end

  defp summary_face("top-bar") do
    [
      "min-h-target-touch min-w-target-touch flex items-center justify-center",
      "rounded-md text-on-surface-strong",
      "list-none [&::-webkit-details-marker]:hidden"
    ]
  end

  # The rail scrolls, so a panel lifted out of its flow would be clipped by the column
  # it belongs to. The top bar's is lifted over the surface, which does not clip it.
  defp panel_face("rail"), do: "pt-3"

  defp panel_face("top-bar") do
    [
      "absolute end-0 z-10 mt-1 w-72 rounded-lg p-4",
      "border-[length:var(--sys-border-width-component)] border-border-strong",
      "bg-surface-overlay"
    ]
  end

  attr :mode, :string, default: nil

  defp tab_bar(assigns) do
    {across, more} = tabs()

    assigns =
      assigns
      |> assign(across: across, more: more)
      |> assign(:in_more?, Enum.any?(more, &(elem(&1, 0) == assigns.mode)))

    ~H"""
    <nav
      aria-label="Modes"
      class={[
        "md:hidden relative flex items-stretch",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <.tab
        :for={{slug, noun, glyph, what, at} <- @across}
        slug={slug}
        noun={noun}
        glyph={glyph}
        what={what}
        at={at}
        current={@mode == slug}
      />

      <%!-- The rest, one press away. A disclosure, so it opens without a round trip and
            closes as any disclosure does; the current mode, where it is one of these, marks
            More as current as well as itself, so the bar says where the person is. --%>
      <details id="tab-more" class="group grow basis-0">
        <summary
          id="tab-more-summary"
          class={[tab_face(@in_more?), "w-full list-none [&::-webkit-details-marker]:hidden"]}
        >
          <.icon name="hero-bars-3-mini" />
          <span>More</span>
        </summary>
        <%!-- Out of the layout until opened: a closed disclosure's content is still laid
              out in some engines, and a menu laid out over the surface is in its way. --%>
        <ul class={[
          "absolute inset-x-0 bottom-full hidden flex-col p-2 group-open:flex",
          "border-t-[length:var(--sys-border-width-component)] border-border-strong",
          "bg-surface-overlay"
        ]}>
          <li :for={{slug, noun, glyph, what, at} <- @more}>
            <.more_tab
              slug={slug}
              noun={noun}
              glyph={glyph}
              what={what}
              at={at}
              current={@mode == slug}
            />
          </li>
        </ul>
      </details>
    </nav>
    """
  end

  attr :slug, :string, required: true
  attr :noun, :string, required: true
  attr :glyph, :string, required: true
  attr :what, :string, required: true
  attr :at, :string, default: nil
  attr :current, :boolean, required: true

  defp more_tab(%{at: nil} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"tab-#{@slug}"}
      aria-describedby={"tab-#{@slug}-why"}
      class={[more_face(false), "w-full disabled:opacity-100 text-on-surface-muted"]}
    >
      <.icon name={@glyph} />
      <span>{@noun}</span>
    </button>
    <p id={"tab-#{@slug}-why"} class="sr-only">
      {@noun} shows {@what}. This deployment serves no surface for it.
    </p>
    """
  end

  defp more_tab(assigns) do
    ~H"""
    <.link
      id={"tab-#{@slug}"}
      navigate={@at}
      aria-current={@current && "page"}
      class={more_face(@current)}
    >
      <.icon name={@glyph} />
      <span>{@noun}</span>
    </.link>
    """
  end

  # A row of the menu, the current one marked by A.8.3's separate indicator on its
  # starting edge as the rail's is, and the others padded by its width.
  defp more_face(current) do
    [
      "min-h-target-touch flex items-center gap-3 rounded-md pe-3 text-body-md",
      if(current,
        do: [
          "ps-3 border-s-[length:var(--sys-border-width-component)] border-border-strong",
          "bg-fill-subtle text-on-surface-strong"
        ],
        else:
          "ps-[calc(var(--spacing)*3+var(--sys-border-width-component))] text-on-surface-strong"
      )
    ]
  end

  attr :slug, :string, required: true
  attr :noun, :string, required: true
  attr :glyph, :string, required: true
  attr :what, :string, required: true
  attr :at, :string, default: nil
  attr :current, :boolean, required: true

  defp tab(%{at: nil} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"tab-#{@slug}"}
      aria-current={@current && "page"}
      aria-describedby={"tab-#{@slug}-why"}
      class={[tab_face(@current), "disabled:opacity-100"]}
    >
      <.icon name={@glyph} />
      <span>{@noun}</span>
    </button>
    <p id={"tab-#{@slug}-why"} class="sr-only">
      {@noun} shows {@what}. This deployment serves no surface for it.
    </p>
    """
  end

  defp tab(%{current: true} = assigns) do
    ~H"""
    <.link id={"tab-#{@slug}"} patch={@at} aria-current="page" class={tab_face(true)}>
      <.icon name={@glyph} />
      <span>{@noun}</span>
    </.link>
    """
  end

  defp tab(assigns) do
    ~H"""
    <.link id={"tab-#{@slug}"} navigate={@at} class={tab_face(false)}>
      <.icon name={@glyph} />
      <span>{@noun}</span>
    </.link>
    """
  end

  # The five share the bar's width equally.
  #
  # The current tab is marked by a bar along its top edge (A.8.3's separate indicator),
  # which only it carries — an ink step is colour, and under forced colours every tab's ink
  # is the system's. The others take the bar's width as padding, so nothing moves.
  defp tab_face(current) do
    [
      "grow basis-0 min-w-0 min-h-target-touch flex flex-col items-center justify-center gap-1",
      "px-3 pb-2 text-caption",
      if(current,
        do: [
          "pt-2 border-t-[length:var(--sys-border-width-component)] border-border-strong",
          "text-on-surface-strong"
        ],
        else:
          "pt-[calc(var(--spacing)*2+var(--sys-border-width-component))] text-on-surface-muted"
      )
    ]
  end
end
