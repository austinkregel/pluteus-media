defmodule PluteusWeb.Chrome do
  @moduledoc "The chrome every rendered surface sits inside."
  use PluteusWeb, :html

  alias Pluteus.Assets
  alias Pluteus.Browse.Query
  alias Pluteus.Dedup
  alias Pluteus.Ingest
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @none Pluteus.Browse.Entries.none()

  @modes [
    {"continue", "Continue", "hero-play-mini", "/continue"},
    {"recently_added", "Recently added", "hero-plus-mini", "/recently-added"},
    {"people", "People", "hero-user-mini", "/people"},
    {"places", "Places", "hero-map-pin-mini", "/places"},
    {"time", "Time", "hero-clock-mini", "/time"},
    {"sets", "Sets", "hero-rectangle-stack-mini", "/sets"},
    {"everything", "Everything", "hero-squares-2x2-mini", "/everything"}
  ]

  @doc "The modes, each with its noun, glyph and address."
  @spec modes() :: [{String.t(), String.t(), String.t(), String.t()}]
  def modes, do: @modes

  @doc "Every mode and the address it answers at."
  @spec addressed() :: [{String.t(), String.t()}]
  def addressed, do: for({mode, _noun, _glyph, at} <- @modes, do: {mode, at})

  @across ~w(continue people everything time)

  @doc "The modes the tab bar carries, and the rest behind More."
  @spec tabs() :: {[tuple()], [tuple()]}
  def tabs do
    across = Enum.map(@across, fn slug -> Enum.find(@modes, &(elem(&1, 0) == slug)) end)

    {across, @modes -- across}
  end

  @doc "Wraps a surface in the chrome."
  attr :principal_name, :string,
    default: nil,
    doc: "the name of the acting principal's person, or nil"

  attr :contexts, :map, required: true, doc: "the intent each stored modifier carries"
  attr :findings, :integer, required: true, doc: "how many findings are uncleared"
  attr :mode, :string, default: nil, doc: "the current mode, where a surface is one"
  attr :announcement, :string, default: "", doc: "what the live region currently says"

  attr :query, :any,
    default: nil,
    doc: "the browse query this surface is showing, where it is a browse surface"

  attr :labels, :map, default: %{}, doc: "the name each narrowing is known by"
  attr :socket, :map, required: true, doc: "the socket the player is rendered into"
  attr :transport, :map, required: true, doc: "the session the player mounts from"

  attr :carries_medium, :boolean,
    default: false,
    doc: "whether the surface holds a medium of its own"

  attr :page, :string, default: nil, doc: "the page this surface is, other than a mode"

  attr :rail_collapsed, :boolean,
    default: false,
    doc: "whether the rail is collapsed to its glyphs"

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

  attr :principal_name, :string, default: nil
  attr :mode, :string, default: nil
  attr :query, :any, default: nil
  attr :labels, :map, default: %{}
  attr :contexts, :map, required: true
  attr :findings, :integer, required: true

  attr :collapsed, :boolean,
    default: false,
    doc: "whether the surface takes the width"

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
          aria-label={if @collapsed, do: "Show the mode names", else: "Hide the mode names"}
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
          :for={{slug, noun, glyph, at} <- modes()}
          slug={slug}
          noun={noun}
          glyph={glyph}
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

  attr :query, :any, default: nil
  attr :labels, :map, default: %{}

  defp narrowed_by(%{query: nil} = assigns), do: ~H""

  defp narrowed_by(assigns) do
    assigns = assign(assigns, :narrowings, Query.narrowings(assigns.query))

    ~H"""
    <div :if={@narrowings != [] or @query.term} class="flex flex-col gap-2 px-3 pt-6">
      <h2 class="text-title-md font-medium text-on-surface-strong">Narrowed by</h2>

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

  defp applied_chip do
    [
      "min-h-target-touch flex items-center gap-2 rounded-full ps-4 pe-3",
      "border-[length:var(--sys-border-width-component)] border-border-strong",
      "bg-surface-overlay text-body-md text-on-surface-strong"
    ]
  end

  attr :axis, :string, required: true
  attr :value, :string, required: true

  defp chip_glyph(%{axis: "category"} = assigns) when assigns.value != @none do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.value))

    ~H"""
    <.icon name={micro(@mark.glyph)} class={["shrink-0", PluteusWeb.Picture.hue(@mark.class)]} />
    """
  end

  defp chip_glyph(assigns), do: ~H""

  defp micro(glyph), do: glyph <> "-micro"

  @doc "The address a query is shown at."
  @spec address(Query.t()) :: String.t()
  def address(%Query{term: nil} = query) do
    {_slug, _noun, _glyph, at} = Enum.find(@modes, &(elem(&1, 0) == query.mode))

    with_params(at, Query.to_params(query))
  end

  def address(%Query{} = query), do: searched_at(query)

  @doc "The search surface's address for a query."
  @spec searched_at(Query.t() | nil) :: String.t()
  def searched_at(nil), do: "/search"
  def searched_at(%Query{} = query), do: with_params("/search", Query.search_params(query))

  defp with_params(at, params) when params == %{}, do: at
  defp with_params(at, params), do: at <> "?" <> URI.encode_query(params)

  @doc "What a narrowing to an axis's absence is called."
  @spec absent(String.t()) :: String.t()
  def absent("category"), do: "No kind recorded"
  def absent("decade"), do: "Undated"
  def absent("place"), do: "No place recorded"

  defp label(axis, @none, _labels), do: absent(axis)
  defp label("looked", "no", _labels), do: "Not looked at by you"

  defp label("category", value, _labels), do: Surfaces.category_icon(value).name

  defp label("arrived", value, _labels) do
    "Arrived " <> Calendar.strftime(Date.from_iso8601!(value), "%-d %B %Y")
  end

  defp label("person", value, labels), do: Map.fetch!(labels, value)
  defp label("place", value, labels), do: Map.fetch!(labels, value)

  defp label(_axis, value, _labels), do: value

  defp identified?(_axis, @none), do: false
  defp identified?(axis, _value), do: axis in ["person", "place"]

  defp said_label(axis, @none, _labels), do: absent(axis)

  defp said_label(axis, value, labels) when axis in ["person", "place"],
    do: PluteusWeb.Words.isolated(label(axis, value, labels))

  defp said_label(axis, value, labels), do: label(axis, value, labels)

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
        Needs a sign-in as another identity at the identity provider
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
        Needs a sign-in as another identity at the identity provider
      </p>
    </div>
    """
  end

  defp who(nil), do: "a principal with no person"
  defp who(principal_name), do: principal_name

  defp said_who(nil), do: who(nil)
  defp said_who(principal_name), do: PluteusWeb.Words.isolated(principal_name)

  attr :collapsed, :boolean, default: false
  attr :query, :any, default: nil

  defp search(%{collapsed: true} = assigns) do
    ~H"""
    <div class="flex justify-center px-2 pb-4">
      <.link
        id="rail-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search"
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

  defp search(assigns) do
    ~H"""
    <form id="rail-search-form" role="search" phx-submit="search" class="px-4 pb-4">
      <label for="rail-search" class="sr-only">Search</label>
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

  defp carried(nil), do: []
  defp carried(query), do: query |> Query.search(nil) |> Query.search_params() |> Enum.sort()

  attr :slug, :string, required: true
  attr :noun, :string, required: true
  attr :glyph, :string, required: true
  attr :at, :string, required: true
  attr :current, :boolean, required: true
  attr :collapsed, :boolean, default: false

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

  @doc "The count of uncleared findings, undecided pairs and damaged files."
  @spec outstanding() :: non_neg_integer()
  def outstanding,
    do: Ingest.open_finding_count() + Dedup.undecided_count() + length(Assets.findings())

  attr :findings, :integer, required: true
  attr :collapsed, :boolean, default: false
  attr :current, :boolean, default: false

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
      <.link
        id="top-bar-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search"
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
        :for={{slug, noun, glyph, at} <- @across}
        slug={slug}
        noun={noun}
        glyph={glyph}
        at={at}
        current={@mode == slug}
      />

      <details id="tab-more" class="group grow basis-0">
        <summary
          id="tab-more-summary"
          class={[tab_face(@in_more?), "w-full list-none [&::-webkit-details-marker]:hidden"]}
        >
          <.icon name="hero-bars-3-mini" />
          <span>More</span>
        </summary>
        <ul class={[
          "absolute inset-x-0 bottom-full hidden flex-col p-2 group-open:flex",
          "border-t-[length:var(--sys-border-width-component)] border-border-strong",
          "bg-surface-overlay"
        ]}>
          <li :for={{slug, noun, glyph, at} <- @more}>
            <.more_tab
              slug={slug}
              noun={noun}
              glyph={glyph}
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
  attr :at, :string, required: true
  attr :current, :boolean, required: true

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
  attr :at, :string, required: true
  attr :current, :boolean, required: true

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
