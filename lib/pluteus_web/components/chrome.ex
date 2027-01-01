defmodule PluteusWeb.Chrome do
  @moduledoc "The chrome every rendered surface sits inside."
  use PluteusWeb, :html

  import PluteusWeb.Outline

  alias Pluteus.Assets
  alias Pluteus.Browse.Continue
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup.Sets
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Performance.Figures

  @typedoc "How many files are damaged, and how many copies and pairs wait for a decision."
  @type outstanding :: %{damaged: non_neg_integer(), to_decide: non_neg_integer()}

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

  @top ~w(everything continue)
  @browse_by ~w(people places time sets)

  @outlined %{
    "everything" => "home",
    "continue" => "continue",
    "people" => "people",
    "places" => "places",
    "time" => "years",
    "sets" => "collections"
  }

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

  @doc "The kinds held, each with how many, in the order a shelf lists them."
  @spec library() :: [{String.t(), pos_integer()}]
  def library do
    {:ok, everything} = Query.parse("everything", %{})

    held =
      ["category"]
      |> Entries.distributions(everything)
      |> Map.get("category", %{})
      |> Map.delete(@none)

    case Map.keys(held) -- Surfaces.shelved() do
      [] -> :ok
      unshelved -> raise ArgumentError, "#{inspect(unshelved)} are held and not shelved"
    end

    for category <- Surfaces.shelved(), count = held[category], do: {category, count}
  end

  @doc "How many things a principal has left off partway."
  @spec continuing(Ecto.UUID.t(), Profile.t()) :: non_neg_integer()
  def continuing(principal_id, %Profile{} = profile),
    do: principal_id |> Continue.entries(profile) |> length()

  @doc "Wraps a surface in the chrome."
  attr :identity, :map,
    required: true,
    doc: "who is signed in, from `PluteusWeb.Interface.identity/2`"

  attr :library, :list, required: true, doc: "the kinds held, from `library/0`"
  attr :continuing, :integer, required: true, doc: "how many are left off, from `continuing/2`"
  attr :contexts, :map, required: true, doc: "the intent each stored modifier carries"
  attr :findings, :map, required: true, doc: "what `outstanding/0` counts"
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

  attr :narrow, :boolean,
    default: false,
    doc: "whether the rail starts collapsed here until a person chooses"

  attr :page, :string, default: nil, doc: "the page this surface is, other than a mode"

  slot :inner_block, required: true

  def shell(assigns) do
    ~H"""
    <div
      id="shell"
      phx-hook="Focus"
      data-rail-narrow={@narrow}
      class="h-dvh overflow-hidden bg-surface-subtle flex flex-col"
    >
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
          continuing={@continuing}
          mode={@mode}
          query={@query}
          labels={@labels}
          contexts={@contexts}
          findings={@findings}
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
  attr :continuing, :integer, required: true
  attr :mode, :string, default: nil
  attr :query, :any, default: nil
  attr :labels, :map, default: %{}
  attr :contexts, :map, required: true
  attr :findings, :map, required: true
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
      aria-label="Pluteus"
      class={[
        "relative hidden md:flex shrink-0 flex-col w-[15rem] py-[0.75rem]",
        "rail-collapsed:w-[4rem] rail-collapsed:items-center rail-collapsed:py-[0.5rem]",
        "border-e-[length:var(--sys-border-width-hairline)] border-surface-overlay",
        "forced-colors:border-border-subtle bg-surface-base"
      ]}
    >
      <div class="flex shrink-0 items-center gap-[0.625rem] px-[0.75rem] rail-collapsed:hidden">
        <div class="flex h-[2.75rem] grow items-center gap-[0.625rem] ps-[0.5rem] pe-[0.25rem]">
          <.mark />
          <.link
            id="rail-home"
            navigate={~p"/everything"}
            class="flex grow items-center self-stretch text-body-md leading-[1.5rem] font-semibold text-on-surface-strong"
          >
            Pluteus
          </.link>
          <button
            type="button"
            id="rail-collapse"
            data-rail-toggle="expanded"
            aria-expanded="true"
            aria-controls="rail"
            aria-label="Hide names"
            class={[
              "flex size-[2rem] shrink-0 items-center justify-center rounded-md",
              "text-on-surface-muted hover:bg-fill-subtle hover:text-on-surface-strong"
            ]}
          >
            <.outline name="sidebar" size="18" />
          </button>
        </div>
      </div>

      <button
        type="button"
        id="rail-expand"
        data-rail-toggle="collapsed"
        aria-expanded="false"
        aria-controls="rail"
        aria-label="Show names"
        class={[
          "hidden rail-collapsed:flex size-[3rem] shrink-0 items-center justify-center rounded-md",
          "text-on-surface-muted hover:bg-fill-subtle hover:text-on-surface-strong"
        ]}
      >
        <.outline name="sidebar" />
      </button>

      <div
        id="rail-scroll"
        class={[
          "flex min-h-0 grow flex-col gap-[0.125rem] overflow-y-auto px-[0.75rem] pb-[0.75rem]",
          "rail-collapsed:items-center rail-collapsed:gap-[0.25rem] rail-collapsed:px-[0.5rem]",
          "rail-collapsed:pt-[0.25rem]"
        ]}
      >
        <.search query={@query} />

        <ul class="flex flex-col gap-[0.125rem] rail-collapsed:gap-[0.25rem]">
          <li :for={{slug, _noun, _glyph, at} <- @top}>
            <.mode
              slug={slug}
              noun={rail_noun(slug)}
              at={at}
              current={home?(slug, @mode, @query, @kind)}
              count={if slug == "continue" and @continuing > 0, do: @continuing}
            />
          </li>
        </ul>

        <.group id="rail-library" label="Library">
          <li :for={{category, count} <- @library}>
            <.kind category={category} count={count} current={@kind == category} />
          </li>
          <li
            :if={@library == []}
            id="rail-library-none"
            class="ps-[0.75rem] text-body-sm leading-[1.25rem] text-on-surface-muted rail-collapsed:sr-only"
          >
            Nothing held
          </li>
        </.group>

        <.group id="rail-browse" label="Browse by">
          <li :for={{slug, noun, _glyph, at} <- @browse_by}>
            <.mode slug={slug} noun={noun} at={at} current={@mode == slug} />
          </li>
        </.group>

        <.narrowed_by query={@query} labels={@labels} />
      </div>

      <div class={[
        "mx-[0.75rem] flex flex-col gap-[0.125rem] pt-[0.5rem]",
        "border-t-[length:var(--sys-border-width-hairline)] border-surface-overlay",
        "forced-colors:border-border-subtle",
        "rail-collapsed:mx-[0.5rem] rail-collapsed:items-center rail-collapsed:gap-[0.25rem]",
        "rail-collapsed:border-t-0 rail-collapsed:pt-0"
      ]}>
        <.findings_link findings={@findings} current={@page == "findings"} />
        <.identity identity={@identity} contexts={@contexts} page={@page} at="rail" />
      </div>
    </nav>
    """
  end

  defp mark(assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" aria-hidden="true" class="size-[1.5rem] shrink-0">
      <rect x="3" y="5" width="3.5" height="13" rx="1" class="fill-accent-solid" />
      <rect x="8" y="7.5" width="3.5" height="10.5" rx="1" class="fill-accent-deep" />
      <rect
        x="13.6"
        y="5.6"
        width="3.5"
        height="12.6"
        rx="1"
        transform="rotate(-14 15.35 11.9)"
        class="fill-on-accent-soft"
      />
      <rect x="2" y="19" width="20" height="2" rx="1" class="fill-border-strong" />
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

  defp home?("everything", "recently_added", _query, _kind), do: true
  defp home?("everything", "everything", nil, nil), do: true
  defp home?("everything", "everything", query, nil), do: not Query.narrowed?(query)
  defp home?("everything", _mode, _query, _kind), do: false
  defp home?(slug, mode, _query, _kind), do: slug == mode

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp group(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-label"} class="flex flex-col">
      <h2
        id={"#{@id}-label"}
        class={[
          "px-[0.75rem] pt-[1rem] pb-[0.25rem] text-[0.6875rem] leading-[1rem] font-semibold",
          "uppercase tracking-[0.06em] text-on-surface-muted rail-collapsed:sr-only"
        ]}
      >
        {@label}
      </h2>
      <ul class="flex flex-col gap-[0.125rem] rail-collapsed:gap-[0.25rem]">
        {render_slot(@inner_block)}
      </ul>
    </section>
    """
  end

  attr :category, :string, required: true
  attr :count, :integer, required: true
  attr :current, :boolean, required: true

  defp kind(assigns) do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.category))

    ~H"""
    <.link
      id={"kind-rail-#{@category}"}
      navigate={kind_address(@category)}
      aria-current={@current && "page"}
      class={row_face(@current)}
    >
      <.outline name={@mark.outline} class={PluteusWeb.Picture.hue(@mark.class)} />
      <span class="min-w-0 grow truncate rail-collapsed:sr-only">{@mark.name}</span>
      <span class={count_face()}>{@count}</span>
    </.link>
    """
  end

  defp row_face(current) do
    [
      "flex min-h-[2.25rem] items-center gap-[0.75rem] ps-[0.75rem] pe-[0.625rem]",
      "rounded-md text-body-sm leading-[1.25rem]",
      "rail-collapsed:size-[3rem] rail-collapsed:justify-center rail-collapsed:gap-0",
      "rail-collapsed:p-0",
      if(current,
        do: current_face(),
        else: "text-on-surface-muted hover:bg-fill-subtle hover:text-on-surface-strong"
      )
    ]
  end

  defp current_face do
    [
      "bg-accent-solid/14 text-on-accent-soft",
      "forced-colors:forced-color-adjust-none forced-colors:bg-accent-soft"
    ]
  end

  defp count_face,
    do: "text-caption leading-[1rem] tabular-nums text-on-surface-muted rail-collapsed:sr-only"

  attr :query, :any, default: nil
  attr :labels, :map, default: %{}

  defp narrowed_by(%{query: nil} = assigns), do: ~H""

  defp narrowed_by(assigns) do
    assigns = assign(assigns, :narrowings, Query.narrowings(assigns.query))

    ~H"""
    <section
      :if={@narrowings != [] or @query.term}
      aria-labelledby="narrowed-heading"
      class="flex flex-col gap-[0.375rem] rail-collapsed:hidden"
    >
      <h2
        id="narrowed-heading"
        class={[
          "px-[0.75rem] pt-[1rem] pb-[0.25rem] text-[0.6875rem] leading-[1rem] font-semibold",
          "uppercase tracking-[0.06em] text-on-surface-muted"
        ]}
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
        <.outline name="search" size="16" class="text-on-surface-muted" />
        <span class="grow truncate text-start">“<bdi>{@query.term}</bdi>”</span>
        <.outline name="remove" size="16" class="text-on-surface-muted" />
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
        <.outline name="remove" size="16" class="text-on-surface-muted" />
      </button>
    </section>
    """
  end

  defp applied_chip do
    [
      "flex min-h-[2.25rem] items-center gap-[0.5rem] rounded-full",
      "ps-[0.75rem] pe-[0.5rem] py-[0.25rem]",
      "border-[length:var(--sys-border-width-component)] border-border-component-strong",
      "bg-surface-subtle text-body-sm leading-[1.25rem] text-on-surface-strong"
    ]
  end

  attr :axis, :string, required: true
  attr :value, :string, required: true

  defp chip_glyph(%{axis: "category"} = assigns) when assigns.value != @none do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.value))

    ~H"""
    <.outline name={@mark.outline} size="16" class={PluteusWeb.Picture.hue(@mark.class)} />
    """
  end

  defp chip_glyph(assigns), do: ~H""

  @doc "The address a query is shown at."
  @spec address(Query.t()) :: String.t()
  def address(%Query{term: nil} = query) do
    {_slug, _noun, _glyph, at} = mode!(query.mode)

    with_params(at, Query.to_params(query))
  end

  def address(%Query{} = query), do: searched_at(query)

  @doc "The address of everything held of one kind."
  @spec kind_address(String.t()) :: String.t()
  def kind_address(category),
    do: address(Query.narrow(%Query{mode: "everything"}, "category", category))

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

  defp identity(assigns) do
    ~H"""
    <details
      id={"identity-#{@at}"}
      data-overlay
      class={["group/identity", @at == "top-bar" && "relative"]}
    >
      <summary
        id={"identity-#{@at}-summary"}
        aria-label={"#{shown_as(@identity)}, #{role(@identity.role)}"}
        class={[
          "flex cursor-pointer items-center rounded-md list-none [&::-webkit-details-marker]:hidden",
          "text-on-surface-strong hover:bg-fill-subtle group-open/identity:bg-on-surface-strong/6",
          summary_face(@at)
        ]}
      >
        <.avatar identity={@identity} />
        <span :if={@at == "rail"} class="flex min-w-0 grow flex-col rail-collapsed:hidden">
          <bdi id="identity-rail-name" class="truncate text-body-sm leading-[1.25rem]">
            {shown_as(@identity)}
          </bdi>
          <span class="truncate text-caption leading-[1rem] text-on-surface-muted">
            {role(@identity.role)}
          </span>
        </span>
        <.outline
          :if={@at == "rail"}
          name="up-down"
          size="16"
          class="text-on-surface-muted rail-collapsed:hidden"
        />
      </summary>

      <div class={[
        "absolute z-20 flex flex-col gap-px p-[0.25rem] overflow-y-auto rounded-lg",
        "max-h-[calc(100dvh-6rem)]",
        "border-[length:var(--sys-border-width-hairline)] border-border-component",
        "bg-surface-overlay shadow-[0_1.5rem_3rem_-0.75rem_rgba(0,0,0,0.55)]",
        panel_place(@at)
      ]}>
        <div class="flex flex-col px-[0.75rem] pt-[0.5rem] pb-[0.625rem]">
          <bdi
            id={"identity-#{@at}-held"}
            class="break-words text-body-sm leading-[1.25rem] text-on-surface-strong"
          >
            {shown_as(@identity)}
          </bdi>
          <span class="text-caption leading-[1rem] text-on-surface-muted">
            {held_as(@identity)}
          </span>
        </div>

        <div class="my-[0.125rem] h-px bg-border-component"></div>

        <.menu_link
          id={"#{@at}-account"}
          at={@at}
          to={~p"/account"}
          glyph="account"
          noun="Account"
          current={@page == "account"}
        />
        <.menu_link
          id={"#{@at}-presentation"}
          at={@at}
          to={~p"/account#presentation"}
          glyph="presentation"
          noun="Presentation"
        />
        <.menu_link
          id={"#{@at}-notices"}
          at={@at}
          to={~p"/notices"}
          glyph="notices"
          noun="Notices"
          current={@page == "notices"}
        />
        <.menu_link
          :if={@identity.role == "administrator"}
          id={"#{@at}-settings"}
          at={@at}
          to={~p"/settings"}
          glyph="settings"
          noun="Settings"
          current={@page == "settings"}
        />

        <div class="my-[0.125rem] h-px bg-border-component"></div>

        <div
          id={"#{@at}-theme"}
          role="group"
          aria-label="Theme"
          class="m-[0.25rem] flex gap-[0.125rem] rounded-md bg-surface-subtle p-[0.125rem]"
        >
          <.theme at={@at} context="dark" noun="Dark" contexts={@contexts} />
          <.theme at={@at} context="light" noun="Light" contexts={@contexts} />
        </div>
      </div>
    </details>
    """
  end

  defp summary_face("rail") do
    [
      "h-[3.25rem] gap-[0.75rem] px-[0.5rem]",
      "rail-collapsed:size-[3rem] rail-collapsed:justify-center rail-collapsed:gap-0 rail-collapsed:p-0"
    ]
  end

  defp summary_face("top-bar"), do: "size-[3rem] justify-center"

  defp panel_place("rail") do
    [
      "start-[0.75rem] end-[0.75rem] bottom-[4.25rem]",
      "rail-collapsed:start-full rail-collapsed:end-auto rail-collapsed:bottom-[0.5rem]",
      "rail-collapsed:ms-[0.5rem] rail-collapsed:w-[15rem]"
    ]
  end

  defp panel_place("top-bar"), do: "top-full end-0 mt-[0.25rem] w-[min(15rem,calc(100vw-1rem))]"

  attr :at, :string, required: true
  attr :context, :string, required: true
  attr :noun, :string, required: true
  attr :contexts, :map, required: true

  defp theme(assigns) do
    ~H"""
    <button
      type="button"
      id={"#{@at}-theme-#{@context}"}
      data-modifier="theme"
      data-context={@context}
      aria-pressed={to_string(Map.get(@contexts, "theme") == @context)}
      class={[
        "flex flex-1 items-center justify-center gap-[0.375rem]",
        if(@at == "rail", do: "h-[1.875rem]", else: "min-h-target-touch"),
        "rounded-[0.375rem] text-caption leading-[1rem] text-on-surface-muted",
        "border-[length:var(--sys-border-width-component)] border-transparent",
        "hover:text-on-surface-strong",
        "aria-pressed:bg-border-subtle aria-pressed:border-border-strong",
        "aria-pressed:text-on-surface-strong",
        "forced-colors:forced-color-adjust-none forced-colors:aria-pressed:bg-accent-soft",
        "forced-colors:aria-pressed:text-on-accent-soft"
      ]}
    >
      <.outline name={@context} size="14" />
      {@noun}
    </button>
    """
  end

  attr :identity, :map, required: true

  defp avatar(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "flex size-[2rem] shrink-0 items-center justify-center rounded-full",
        "bg-accent-solid/16 text-data leading-[1rem] font-semibold text-on-accent-soft",
        "forced-colors:forced-color-adjust-none forced-colors:bg-accent-soft"
      ]}
    >
      <%= case initial(@identity) do %>
        <% nil -> %>
          <.outline name="account" size="16" />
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
  attr :at, :string, required: true, values: ~w(rail top-bar)
  attr :to, :string, required: true
  attr :glyph, :string, required: true
  attr :noun, :string, required: true
  attr :current, :boolean, default: false

  defp menu_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      aria-current={@current && "page"}
      class={[
        "flex items-center gap-[0.75rem] rounded-sm px-[0.75rem]",
        if(@at == "rail", do: "h-[2rem]", else: "min-h-target-touch"),
        "text-data leading-[1.25rem]",
        if(@current,
          do: current_face(),
          else: "text-on-surface-strong hover:bg-fill-subtle-strong"
        )
      ]}
    >
      <.outline name={@glyph} size="16" class={!@current && "text-on-surface-muted"} />
      {@noun}
    </.link>
    """
  end

  attr :query, :any, default: nil

  defp search(assigns) do
    ~H"""
    <form
      id="rail-search-form"
      role="search"
      phx-submit="search"
      class="relative mt-[0.25rem] mb-[0.625rem] rail-collapsed:hidden"
    >
      <label for="rail-search" class="sr-only">Search</label>
      <.outline
        name="search"
        size="16"
        class="pointer-events-none absolute start-[0.6875rem] top-1/2 -translate-y-1/2 text-on-surface-muted"
      />
      <input
        id="rail-search"
        type="search"
        name="q"
        value={@query && @query.term}
        placeholder="Search"
        dir="auto"
        class={[
          "block w-full h-[2.25rem] rounded-md ps-[2.125rem] pe-[0.75rem]",
          "text-body-sm border-[length:var(--sys-border-width-component)]",
          "border-border-component-strong focus:border-border-strong",
          "bg-surface-subtle text-on-surface-strong placeholder:text-on-surface-muted"
        ]}
      />
      <input :for={{name, value} <- carried(@query)} type="hidden" name={name} value={value} />
    </form>

    <.link
      id="rail-search-collapsed"
      navigate={searched_at(@query && Query.search(@query, nil))}
      aria-label="Search"
      class={[
        "hidden rail-collapsed:flex size-[3rem] items-center justify-center rounded-md",
        "text-on-surface-muted hover:bg-fill-subtle hover:text-on-surface-strong"
      ]}
    >
      <.outline name="search" />
    </.link>
    """
  end

  defp carried(nil), do: []
  defp carried(query), do: query |> Query.search(nil) |> Query.search_params() |> Enum.sort()

  attr :slug, :string, required: true
  attr :noun, :string, required: true
  attr :at, :string, required: true
  attr :current, :boolean, required: true
  attr :count, :integer, default: nil

  defp mode(assigns) do
    assigns = assign(assigns, :glyph, Map.fetch!(@outlined, assigns.slug))

    ~H"""
    <.link
      :if={@current}
      id={"mode-#{@slug}"}
      patch={@at}
      aria-current="page"
      class={row_face(true)}
    >
      <.outline name={@glyph} />
      <span class="grow rail-collapsed:sr-only">{@noun}</span>
      <span :if={@count} id={"mode-#{@slug}-count"} class={count_face()}>{@count}</span>
    </.link>
    <.link :if={!@current} id={"mode-#{@slug}"} navigate={@at} class={row_face(false)}>
      <.outline name={@glyph} />
      <span class="grow rail-collapsed:sr-only">{@noun}</span>
      <span :if={@count} id={"mode-#{@slug}-count"} class={count_face()}>{@count}</span>
    </.link>
    """
  end

  @doc "How many files are damaged, and how many copies and pairs wait for a decision."
  @spec outstanding() :: outstanding()
  def outstanding, do: %{damaged: Assets.damaged_count(), to_decide: Sets.waiting_count()}

  defp foremost(%{damaged: damaged}) when damaged > 0,
    do: {:error, "#{Figures.count(damaged)} damaged"}

  defp foremost(%{to_decide: to_decide}) when to_decide > 0,
    do: {:warning, "#{Figures.count(to_decide)} to decide"}

  defp foremost(%{}), do: {nil, "Nothing to decide"}

  attr :id, :string, default: nil
  attr :status, :atom, required: true, values: [:error, :warning]
  attr :class, :any, required: true

  defp status_mark(assigns) do
    ~H"""
    <span id={@id} aria-hidden="true" class={["items-center justify-center", @class]}>
      <.icon
        :if={@status == :error}
        name="hero-exclamation-circle-micro"
        class="text-status-error forced-colors:text-inherit forced-color-adjust-none"
      />
      <span
        :if={@status == :warning}
        class="size-[0.375rem] rounded-full bg-status-warning forced-colors:bg-current forced-color-adjust-none"
      >
      </span>
    </span>
    """
  end

  attr :findings, :map, required: true
  attr :current, :boolean, default: false

  defp findings_link(assigns) do
    {status, said} = foremost(assigns.findings)
    assigns = assign(assigns, status: status, said: said)

    ~H"""
    <.link
      id="rail-findings"
      navigate={~p"/findings"}
      aria-current={@current && "page"}
      class={["relative", row_face(@current)]}
    >
      <.outline name="findings" />
      <span class="flex min-w-0 grow flex-wrap items-center gap-x-[0.75rem] rail-collapsed:contents">
        <span class="grow rail-collapsed:sr-only">Findings</span>
        <span
          id="rail-findings-count"
          class={[
            "inline-flex items-center gap-[0.375rem] whitespace-nowrap text-caption leading-[1rem]",
            "rail-collapsed:sr-only",
            !@current && worded(@status)
          ]}
        >
          <.status_mark :if={@status} status={@status} class="inline-flex" />
          {@said}
        </span>
      </span>
      <.status_mark
        :if={@status}
        id="rail-findings-mark"
        status={@status}
        class="absolute end-[0.25rem] top-[0.25rem] hidden size-[1rem] rail-collapsed:flex"
      />
    </.link>
    """
  end

  defp worded(nil), do: "text-on-surface-muted"
  defp worded(_status), do: "text-on-surface-strong"

  attr :identity, :map, required: true
  attr :contexts, :map, required: true
  attr :findings, :map, required: true
  attr :query, :any, default: nil
  attr :page, :string, default: nil

  defp top_bar(assigns) do
    {status, said} = foremost(assigns.findings)
    assigns = assign(assigns, status: status, said: said)

    ~H"""
    <div class={[
      "md:hidden flex items-center gap-[0.25rem] ps-[1rem] pe-[0.5rem]",
      "min-h-target-touch",
      "border-b-[length:var(--sys-border-width-hairline)] border-surface-overlay",
      "forced-colors:border-border-subtle bg-surface-base"
    ]}>
      <.link
        id="top-bar-home"
        navigate={~p"/everything"}
        class="flex min-h-target-touch grow items-center gap-[0.625rem]"
      >
        <.mark />
        <span class="text-body-md leading-[1.5rem] font-semibold text-on-surface-strong">
          Pluteus
        </span>
      </.link>
      <.link
        id="top-bar-search"
        navigate={searched_at(@query && Query.search(@query, nil))}
        aria-label="Search"
        class="flex size-[3rem] shrink-0 items-center justify-center rounded-md text-on-surface-muted"
      >
        <.outline name="search" />
      </.link>
      <.link
        id="top-bar-findings"
        navigate={~p"/findings"}
        aria-current={@page == "findings" && "page"}
        aria-label={"Findings · #{@said}"}
        class="relative flex size-[3rem] shrink-0 items-center justify-center rounded-md text-on-surface-muted"
      >
        <.outline name="findings" />
        <.status_mark
          :if={@status}
          id="top-bar-findings-mark"
          status={@status}
          class="absolute end-[0.5rem] top-[0.5rem] flex size-[1rem]"
        />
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

      <details id="tab-more" data-overlay class="group grow basis-0">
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
              class={more_face(@mode == slug)}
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

  defp more_face(current) do
    [
      "min-h-target-touch flex items-center gap-3 rounded-md px-2 text-body-sm font-medium",
      if(current,
        do: current_face(),
        else: "text-on-surface-strong hover:bg-fill-subtle-strong"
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
      "relative grow basis-0 min-w-0 min-h-target-touch flex flex-col items-center justify-center",
      "gap-1 px-3 py-2 text-caption font-medium",
      if(current,
        do: [
          "text-on-surface-strong [&>svg]:text-accent-solid",
          "before:absolute before:top-0 before:inset-x-4 before:h-1 before:rounded-full",
          "before:bg-accent-solid"
        ],
        else: "text-on-surface-muted"
      )
    ]
  end
end
