defmodule PluteusWeb.Chrome do
  @moduledoc "The chrome every rendered surface sits inside."
  use PluteusWeb, :html

  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Dedup
  alias Pluteus.Ingest
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @none Entries.none()

  @modes [
    {"continue", "Continue", "hero-play-mini", "/continue"},
    {"recently_added", "Recently added", "hero-plus-mini", "/recently-added"},
    {"people", "People", "hero-user-mini", "/people"},
    {"places", "Places", "hero-map-pin-mini", "/places"},
    {"time", "Years", "hero-clock-mini", "/time"},
    {"sets", "Collections", "hero-rectangle-stack-mini", "/sets"},
    {"everything", "Everything", "hero-squares-2x2-mini", "/everything"}
  ]

  @top ~w(everything continue recently_added)
  @browse_by ~w(people places time sets)

  @doc "The modes, each with its noun, glyph and address."
  @spec modes() :: [{String.t(), String.t(), String.t(), String.t()}]
  def modes, do: @modes

  @doc "Every mode and the address it answers at."
  @spec addressed() :: [{String.t(), String.t()}]
  def addressed, do: for({mode, _noun, _glyph, at} <- @modes, do: {mode, at})

  @across ~w(everything continue people time)

  @doc "The modes the tab bar carries, and the rest behind More."
  @spec tabs() :: {[tuple()], [tuple()]}
  def tabs do
    across = Enum.map(@across, &mode!/1)

    {across, @modes -- across}
  end

  defp mode!(slug), do: Enum.find(@modes, &(elem(&1, 0) == slug))

  @doc "What the rail and the tab bar call a mode."
  @spec rail_noun(String.t()) :: String.t()
  def rail_noun("everything"), do: "Home"
  def rail_noun(slug), do: slug |> mode!() |> elem(1)

  @doc "The kinds held, each with how many, most held first."
  @spec library() :: [{String.t(), pos_integer()}]
  def library do
    {:ok, everything} = Query.parse("everything", %{})

    ["category"]
    |> Entries.distributions(everything)
    |> Map.get("category", %{})
    |> Enum.reject(fn {value, _count} -> value == @none end)
    |> Enum.sort_by(fn {value, count} -> {-count, value} end)
  end

  @doc "Wraps a surface in the chrome."
  attr :identity, :map,
    required: true,
    doc: "who is signed in, from `PluteusWeb.Interface.identity/2`"

  attr :library, :list, required: true, doc: "the kinds held, from `library/0`"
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
    <div id="shell" phx-hook="Focus" class="h-dvh overflow-hidden bg-surface-subtle flex flex-col">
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
          identity={@identity}
          library={@library}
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
            identity={@identity}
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

  attr :identity, :map, required: true
  attr :library, :list, required: true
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
    assigns =
      assign(assigns,
        top: Enum.map(@top, &mode!/1),
        browse_by: Enum.map(@browse_by, &mode!/1),
        kind: kind_shown(assigns.query)
      )

    ~H"""
    <nav
      id="rail"
      aria-label="Library"
      class={[
        "hidden md:flex shrink-0 flex-col overflow-y-auto",
        if(@collapsed, do: "w-16", else: "w-60"),
        "border-e-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-base"
      ]}
    >
      <div class={[
        "flex h-14 shrink-0 items-center gap-2",
        if(@collapsed, do: "justify-center px-2", else: "ps-4 pe-2")
      ]}>
        <.link
          id="rail-home"
          navigate={~p"/everything"}
          aria-label={@collapsed && "Pluteus"}
          class="flex min-w-0 grow items-center gap-2 rounded-md"
        >
          <.mark />
          <span :if={!@collapsed} class="text-body-md font-semibold text-on-surface-strong">
            Pluteus
          </span>
        </.link>

        <button
          :if={@collapsible}
          type="button"
          id="rail-toggle"
          phx-click="rail-toggle"
          aria-expanded={to_string(!@collapsed)}
          aria-controls="rail"
          aria-label={if @collapsed, do: "Show names", else: "Hide names"}
          class={[
            "min-h-control-height min-w-control-height flex shrink-0 items-center justify-center",
            "rounded-md text-on-surface-muted hover:bg-fill-subtle"
          ]}
        >
          <.icon name={if @collapsed, do: "hero-chevron-right-mini", else: "hero-chevron-left-mini"} />
        </button>
      </div>

      <.search collapsed={@collapsed} query={@query} />

      <div class={["flex flex-col gap-0.5", if(@collapsed, do: "items-center px-2", else: "px-3")]}>
        <.mode
          :for={{slug, _noun, glyph, at} <- @top}
          slug={slug}
          noun={rail_noun(slug)}
          glyph={glyph}
          at={at}
          current={home?(slug, @mode, @query, @kind)}
          collapsed={@collapsed}
        />
      </div>

      <.group id="rail-library" label="Library" collapsed={@collapsed}>
        <.kind
          :for={{category, count} <- @library}
          category={category}
          count={count}
          current={@kind == category}
          collapsed={@collapsed}
        />
        <p
          :if={@library == [] and !@collapsed}
          id="rail-library-none"
          class="px-3 text-body-sm text-on-surface-muted"
        >
          Nothing held
        </p>
      </.group>

      <.group id="rail-browse" label="Browse by" collapsed={@collapsed}>
        <.mode
          :for={{slug, noun, glyph, at} <- @browse_by}
          slug={slug}
          noun={noun}
          glyph={glyph}
          at={at}
          current={@mode == slug}
          collapsed={@collapsed}
        />
      </.group>

      <.narrowed_by :if={!@collapsed} query={@query} labels={@labels} />

      <div class="grow"></div>

      <div class={[
        "flex flex-col gap-1 py-3",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
        if(@collapsed, do: "items-center px-2", else: "px-3")
      ]}>
        <.findings_link
          id="rail-findings"
          findings={@findings}
          collapsed={@collapsed}
          current={@page == "findings"}
        />
        <.identity
          identity={@identity}
          contexts={@contexts}
          page={@page}
          at="rail"
          collapsed={@collapsed}
        />
      </div>
    </nav>
    """
  end

  defp mark(assigns) do
    ~H"""
    <svg viewBox="0 0 20 20" aria-hidden="true" class="size-5 shrink-0 text-accent-solid">
      <rect x="3" y="4" width="3.5" height="12" rx="0.75" fill="currentColor" />
      <rect x="8" y="2.5" width="3.5" height="13.5" rx="0.75" fill="currentColor" opacity="0.7" />
      <rect
        x="13"
        y="5.5"
        width="3.5"
        height="10.5"
        rx="0.75"
        fill="currentColor"
        transform="rotate(14 16.5 16)"
      />
      <rect x="2" y="16.5" width="16" height="1.5" rx="0.75" class="fill-border-strong" />
    </svg>
    """
  end

  defp kind_shown(%Query{mode: "everything", term: nil} = query) do
    case Query.narrowings(query) do
      [{"category", category}] when category != @none -> category
      _other -> nil
    end
  end

  defp kind_shown(_query), do: nil

  defp home?("everything", "everything", nil, nil), do: true
  defp home?("everything", "everything", query, nil), do: not Query.narrowed?(query)
  defp home?("everything", _mode, _query, _kind), do: false
  defp home?(slug, mode, _query, _kind), do: slug == mode

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :collapsed, :boolean, default: false
  slot :inner_block, required: true

  defp group(assigns) do
    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-label"}
      class={["flex flex-col gap-0.5 pt-5", if(@collapsed, do: "items-center px-2", else: "px-3")]}
    >
      <h2
        id={"#{@id}-label"}
        class={[
          "px-3 pb-1 text-caption font-semibold uppercase tracking-[0.06em] text-on-surface-muted",
          @collapsed && "sr-only"
        ]}
      >
        {@label}
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :category, :string, required: true
  attr :count, :integer, required: true
  attr :current, :boolean, required: true
  attr :collapsed, :boolean, default: false

  defp kind(assigns) do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.category))

    ~H"""
    <.link
      id={"kind-rail-#{@category}"}
      navigate={address(Query.narrow(%Query{mode: "everything"}, "category", @category))}
      aria-current={@current && "page"}
      title={@collapsed && "#{@mark.name} · #{@count}"}
      class={row_face(@current, @collapsed)}
    >
      <.icon name={micro(@mark.glyph)} class={["shrink-0", PluteusWeb.Picture.hue(@mark.class)]} />
      <span class={["min-w-0 grow truncate", @collapsed && "sr-only"]}>{@mark.name}</span>
      <span class={["tabular-nums text-caption text-on-surface-muted", @collapsed && "sr-only"]}>
        {@count}
      </span>
    </.link>
    """
  end

  defp row_face(current, collapsed) do
    [
      "relative min-h-control-height flex items-center rounded-md",
      "text-body-sm font-medium",
      if(collapsed, do: "w-full justify-center", else: "gap-3 px-3"),
      if(current,
        do: [
          "bg-accent-soft text-on-accent-soft",
          "before:absolute before:inset-y-2 before:start-0 before:w-[3px] before:rounded-full",
          "before:bg-accent-solid"
        ],
        else: "text-on-surface-muted hover:bg-fill-subtle hover:text-on-surface-strong"
      )
    ]
  end

  attr :query, :any, default: nil
  attr :labels, :map, default: %{}

  defp narrowed_by(%{query: nil} = assigns), do: ~H""

  defp narrowed_by(assigns) do
    assigns = assign(assigns, :narrowings, Query.narrowings(assigns.query))

    ~H"""
    <section
      :if={@narrowings != [] or @query.term}
      aria-labelledby="narrowed-heading"
      class="flex flex-col gap-1.5 px-3 pt-5"
    >
      <h2
        id="narrowed-heading"
        class="px-3 pb-1 text-caption font-semibold uppercase tracking-[0.06em] text-on-surface-muted"
      >
        Narrowed by
      </h2>

      <button
        :if={@query.term}
        type="button"
        id="narrowed-term"
        phx-click="remove-term"
        aria-label={"Remove “#{PluteusWeb.Words.isolated(@query.term)}”"}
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
        aria-label={"Remove #{said_label(axis, value, @labels)}"}
        class={applied_chip()}
      >
        <.chip_glyph axis={axis} value={value} />
        <span class="grow text-start" dir={identified?(axis, value) && "auto"}>
          {label(axis, value, @labels)}
        </span>
        <.icon name="hero-x-mark-micro" />
      </button>
    </section>
    """
  end

  defp applied_chip do
    [
      "min-h-control-height flex items-center gap-2 rounded-full ps-3 pe-2",
      "border-[length:var(--sys-border-width-component)] border-border-strong",
      "bg-surface-overlay text-body-sm text-on-surface-strong"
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
    {_slug, _noun, _glyph, at} = mode!(query.mode)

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
  defp label("looked", "no", _labels), do: "Not looked at"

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

  attr :identity, :map, required: true
  attr :contexts, :map, required: true
  attr :page, :string, default: nil
  attr :at, :string, required: true, values: ~w(rail top-bar)
  attr :collapsed, :boolean, default: false

  defp identity(assigns) do
    ~H"""
    <details id={"identity-#{@at}"} class="relative">
      <summary
        id={"identity-#{@at}-summary"}
        aria-label={(@collapsed or @at == "top-bar") && "#{shown_as(@identity)}, #{role(@identity.role)}"}
        class={[
          "flex min-h-control-height cursor-pointer items-center rounded-md",
          "list-none [&::-webkit-details-marker]:hidden hover:bg-fill-subtle",
          if(@collapsed or @at == "top-bar",
            do: "min-w-control-height justify-center",
            else: "gap-3 px-2 py-1.5"
          )
        ]}
      >
        <.avatar identity={@identity} />
        <span :if={!@collapsed and @at == "rail"} class="flex min-w-0 grow flex-col">
          <bdi
            id={"identity-#{@at}-name"}
            class="break-words text-body-sm font-medium text-on-surface-strong"
          >
            {shown_as(@identity)}
          </bdi>
          <span class="truncate text-caption text-on-surface-muted">{role(@identity.role)}</span>
        </span>
        <.icon
          :if={!@collapsed and @at == "rail"}
          name="hero-chevron-up-down-mini"
          class="shrink-0 text-on-surface-muted"
        />
      </summary>

      <div class={[
        "absolute z-20 w-[min(20rem,calc(100vw-1rem))] rounded-lg p-2",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-overlay",
        panel_place(@at, @collapsed)
      ]}>
        <div class="flex items-center gap-3 px-2 pt-1 pb-3">
          <.avatar identity={@identity} />
          <span class="flex min-w-0 grow flex-col">
            <bdi
              id={"identity-#{@at}-held"}
              class="break-words text-body-sm font-semibold text-on-surface-strong"
            >
              {shown_as(@identity)}
            </bdi>
            <span class="truncate text-caption text-on-surface-muted">
              {held_as(@identity)}
            </span>
          </span>
        </div>

        <div class="flex flex-col border-t-[length:var(--sys-border-width-hairline)] border-border-subtle pt-1">
          <.menu_link
            id={"#{@at}-account"}
            to={~p"/account"}
            glyph="hero-user-circle-mini"
            noun="Account"
            current={@page == "account"}
          />
          <.menu_link
            id={"#{@at}-notices"}
            to={~p"/notices"}
            glyph="hero-information-circle-mini"
            noun="Notices"
            current={@page == "notices"}
          />

          <details id={"contexts-#{@at}"}>
            <summary
              id={"contexts-#{@at}-summary"}
              class={[menu_face(false), "cursor-pointer list-none [&::-webkit-details-marker]:hidden"]}
            >
              <.icon name="hero-bars-3-mini" class="shrink-0" />
              <span class="grow">Presentation</span>
              <.icon name="hero-chevron-up-down-mini" class="shrink-0 text-on-surface-muted" />
            </summary>
            <div class="px-2 pt-2 pb-1">
              <Layouts.context_controls contexts={@contexts} at={@at} />
            </div>
          </details>
        </div>
      </div>
    </details>
    """
  end

  defp panel_place("rail", false), do: "bottom-full start-0 mb-2"
  defp panel_place("rail", true), do: "bottom-0 start-full ms-2"
  defp panel_place("top-bar", _collapsed), do: "top-full end-0 mt-1"

  attr :identity, :map, required: true

  defp avatar(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "flex size-8 shrink-0 items-center justify-center rounded-full",
        "bg-accent-soft text-body-sm font-semibold text-on-accent-soft"
      ]}
    >
      <%= case initial(@identity) do %>
        <% nil -> %>
          <.icon name="hero-user-mini" />
        <% letter -> %>
          {letter}
      <% end %>
    </span>
    """
  end

  defp shown_as(%{name: name}) when is_binary(name), do: name
  defp shown_as(%{username: username}) when is_binary(username), do: username
  defp shown_as(%{name: nil, username: nil}), do: "No name"

  defp initial(%{name: nil, username: nil}), do: nil
  defp initial(identity), do: identity |> shown_as() |> String.first() |> String.upcase()

  defp held_as(%{name: name, username: username, role: role})
       when is_binary(name) and is_binary(username) and name != username,
       do: "#{username} · #{role(role)}"

  defp held_as(%{role: role}), do: role(role)

  defp role("administrator"), do: "Administrator"
  defp role("member"), do: "Member"
  defp role("system"), do: "System"

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :glyph, :string, required: true
  attr :noun, :string, required: true
  attr :current, :boolean, default: false

  defp menu_link(assigns) do
    ~H"""
    <.link id={@id} navigate={@to} aria-current={@current && "page"} class={menu_face(@current)}>
      <.icon name={@glyph} class="shrink-0" />
      <span class="grow">{@noun}</span>
    </.link>
    """
  end

  defp menu_face(current) do
    [
      "min-h-target-touch flex items-center gap-3 rounded-md px-2 text-body-sm font-medium",
      if(current,
        do: [
          "relative bg-accent-soft text-on-accent-soft",
          "before:absolute before:inset-y-2 before:start-0 before:w-[3px] before:rounded-full",
          "before:bg-accent-solid"
        ],
        else: "text-on-surface-strong hover:bg-fill-subtle-strong"
      )
    ]
  end

  attr :collapsed, :boolean, default: false
  attr :query, :any, default: nil

  defp search(%{collapsed: true} = assigns) do
    ~H"""
    <div class="flex justify-center px-2 pb-3">
      <.link
        id="rail-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search"
        class={[
          "min-h-control-height min-w-control-height flex items-center justify-center rounded-md",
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
    <form id="rail-search-form" role="search" phx-submit="search" class="px-3 pb-3">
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
            "w-full min-h-control-height rounded-md ps-10 pe-3 text-body-sm",
            "border-[length:var(--sys-border-width-component)] border-border-component",
            "focus:border-border-strong",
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
    <.link id={"mode-#{@slug}"} patch={@at} aria-current="page" class={row_face(true, @collapsed)}>
      <.icon name={@glyph} class="shrink-0" />
      <span class={["grow", @collapsed && "sr-only"]}>{@noun}</span>
    </.link>
    """
  end

  defp mode(assigns) do
    ~H"""
    <.link
      id={"mode-#{@slug}"}
      navigate={@at}
      class={row_face(false, @collapsed)}
      title={@collapsed && @noun}
    >
      <.icon name={@glyph} class="shrink-0" />
      <span class={["grow", @collapsed && "sr-only"]}>{@noun}</span>
    </.link>
    """
  end

  @doc "The count of uncleared findings, undecided pairs and damaged files."
  @spec outstanding() :: non_neg_integer()
  def outstanding,
    do: Ingest.open_finding_count() + Dedup.undecided_count() + length(Assets.findings())

  attr :id, :string, required: true
  attr :findings, :integer, required: true
  attr :collapsed, :boolean, default: false
  attr :current, :boolean, default: false

  defp findings_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={~p"/findings"}
      aria-current={@current && "page"}
      title={@collapsed && "Findings · #{@findings}"}
      class={["relative", row_face(@current, @collapsed)]}
    >
      <.icon name="hero-exclamation-triangle-mini" class="shrink-0" />
      <span class={["grow", @collapsed && "sr-only"]}>Findings</span>
      <.count id={"#{@id}-count"} findings={@findings} collapsed={@collapsed} />
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :findings, :integer, required: true
  attr :collapsed, :boolean, default: false

  defp count(%{findings: 0, collapsed: true} = assigns), do: ~H""

  defp count(%{findings: 0} = assigns) do
    ~H"""
    <span id={@id} class="tabular-nums text-caption text-on-surface-muted">0</span>
    """
  end

  defp count(assigns) do
    ~H"""
    <span id={@id} class={[
      "rounded-full px-2 tabular-nums text-caption font-semibold",
      "bg-wash-warning text-on-wash-warning",
      @collapsed && "absolute end-0.5 top-0.5"
    ]}>
      {@findings}
    </span>
    """
  end

  attr :identity, :map, required: true
  attr :contexts, :map, required: true
  attr :findings, :integer, required: true
  attr :query, :any, default: nil
  attr :page, :string, default: nil

  defp top_bar(assigns) do
    ~H"""
    <div class={[
      "md:hidden flex items-center gap-1 ps-4 pe-2",
      "min-h-target-touch",
      "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle",
      "bg-surface-base"
    ]}>
      <.link id="top-bar-home" navigate={~p"/everything"} class="flex grow items-center gap-2">
        <.mark />
        <span class="text-body-md font-semibold text-on-surface-strong">Pluteus</span>
      </.link>
      <.link
        id="top-bar-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search"
        class="min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center rounded-md text-on-surface-strong"
      >
        <.icon name="hero-magnifying-glass-mini" />
      </.link>
      <.link
        id="top-bar-findings"
        navigate={~p"/findings"}
        aria-current={@page == "findings" && "page"}
        aria-label={"Findings · #{@findings}"}
        class="relative min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center rounded-md text-on-surface-strong"
      >
        <.icon name="hero-exclamation-triangle-mini" />
        <.count id="top-bar-findings-count" findings={@findings} collapsed />
      </.link>
      <.identity identity={@identity} contexts={@contexts} page={@page} at="top-bar" />
    </div>
    """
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
        "bg-surface-base"
      ]}
    >
      <.tab
        :for={{slug, _noun, glyph, at} <- @across}
        slug={slug}
        noun={rail_noun(slug)}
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
          <li :for={{slug, _noun, glyph, at} <- @more}>
            <.link
              id={"tab-#{slug}"}
              navigate={at}
              aria-current={@mode == slug && "page"}
              class={menu_face(@mode == slug)}
            >
              <.icon name={glyph} class="shrink-0" />
              <span>{rail_noun(slug)}</span>
            </.link>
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
      "relative grow basis-0 min-w-0 min-h-target-touch flex flex-col items-center justify-center",
      "gap-1 px-3 py-2 text-caption font-medium",
      if(current,
        do: [
          "text-on-surface-strong [&>svg]:text-accent-solid",
          "before:absolute before:top-0 before:inset-x-4 before:h-[3px] before:rounded-full",
          "before:bg-accent-solid"
        ],
        else: "text-on-surface-muted"
      )
    ]
  end
end
