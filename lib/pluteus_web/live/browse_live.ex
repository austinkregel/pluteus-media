defmodule PluteusWeb.BrowseLive do
  @moduledoc "A browse mode's surface."

  use PluteusWeb, :surface

  alias Pluteus.Assets
  alias Pluteus.Browse
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Browse.Search
  alias Pluteus.Bulk
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Consumption
  alias Pluteus.Design.World
  alias Pluteus.Places
  alias Pluteus.Playback
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Representation.Absence, as: Evidence
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.LeftOff
  alias PluteusWeb.Members
  alias PluteusWeb.Native
  alias PluteusWeb.Picture
  alias PluteusWeb.Pictures
  alias PluteusWeb.SelectionBar
  alias PluteusWeb.Standing
  alias PluteusWeb.TransportLive
  alias PluteusWeb.Words

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket) do
      :ok = Assets.subscribe_checked()
      :ok = Presentation.subscribe()
    end

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:announcement, "")
     |> assign(:device_id, session["device_id"])
     |> assign(:transport, Interface.transport(session))
     |> assign(selected: [], standing: %{}, shown_assets: MapSet.new(), acted: nil, undo: nil)
     |> assign(:selecting, false)
     |> assign(:pictures, %{})
     |> assign(:recent, nil)
     |> assign(:changed, [])
     |> assign(:every_kind, false)}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket) do
    with {:ok, query} <- parsed(socket.assigns.live_action, params),
         {:ok, window} <- window(params["shown"]) do
      surface =
        Browse.surface(query, socket.assigns.principal_id, socket.assigns.profile, window)

      {:noreply,
       socket
       |> widened(surface, window)
       |> assign(:surface, surface)
       |> assign(:window, window)
       |> assign(:mapped, mapped(surface))
       |> assign(:selected, Enum.filter(socket.assigns.selected, &(&1 in surface.entries)))
       |> assign(standing: rows_standing(surface), shown_assets: shown_assets(surface))
       |> assign(:pictures, pictures(socket.assigns.live_action, surface))
       |> assign(:recent, recent(surface, socket.assigns))
       |> assign(:changed, changed(surface, socket.assigns))}
    else
      {:error, refusal} ->
        {:noreply,
         socket
         |> put_flash(:error, refused(refusal))
         |> assign(surface: nil, pictures: %{}, recent: nil)}
    end
  end

  @recent 8

  defp recent(surface, %{principal_id: principal, profile: profile}) do
    if gateway?(surface) do
      {:ok, query} = Query.parse("recently_added", %{})
      recent = Browse.surface(query, principal, profile, @recent)

      %{surface: recent, pictures: covers(recent)}
    end
  end

  defp window(nil), do: {:ok, Browse.window()}

  defp window(stated) do
    if stated =~ ~r/\A[1-9][0-9]*\z/,
      do: {:ok, String.to_integer(stated)},
      else: {:error, {:not_a_window, stated}}
  end

  defp widened(socket, surface, window) do
    case socket.assigns do
      %{surface: %{query: query, entries: before}, window: was}
      when query == surface.query and window > was and length(surface.entries) > length(before) ->
        first = Enum.at(surface.entries, length(before))

        push_event(socket, "focus-entry", %{
          id: entry_link(socket.assigns.live_action, surface, first)
        })

      %{} ->
        socket
    end
  end

  defp entry_link(:search, _surface, id), do: "row-#{id}"

  defp entry_link(_mode, surface, id),
    do: if(gridded?(surface), do: "tile-#{id}", else: "row-#{id}")

  defp mapped(surface) do
    if places?(surface),
      do: surface.facets["place"] |> offered() |> Enum.map(&elem(&1, 0)) |> Places.mapped(),
      else: nil
  end

  defp rows_standing(surface) do
    if selectable?(surface), do: Bulk.standing(surface.entries), else: %{}
  end

  defp shown_assets(surface) do
    if selectable?(surface),
      do: surface.entries |> Bulk.assets() |> Map.values() |> List.flatten() |> MapSet.new(),
      else: MapSet.new()
  end

  defp selectable?(surface), do: listed?(surface)

  @changes_in_view 5

  defp changed(surface, %{principal_id: viewer, profile: profile}) do
    if selectable?(surface) do
      surface.query
      |> Chrome.address()
      |> Bulk.made_at(@changes_in_view)
      |> Enum.map(&Map.put(&1, :by, made_by(&1.made_by, viewer, profile)))
    else
      []
    end
  end

  defp made_by(viewer, viewer, _profile), do: "by you"

  defp made_by(principal, _viewer, profile) do
    case Interface.principal_name(principal, profile) do
      nil -> "No person"
      name -> "by #{Words.isolated(name)}"
    end
  end

  defp pictures(:search, surface), do: covers(surface)

  defp pictures(_mode, surface) do
    cond do
      not listed?(surface) -> %{}
      gridded?(surface) -> Pictures.of_holdings(entries_by(surface, :borne), "image-640")
      true -> covers(surface)
    end
  end

  defp covers(surface), do: Pictures.of(entries_by(surface, :covers), "image-320")

  defp entries_by(surface, field),
    do: Enum.map(surface.entries, &{&1, Map.fetch!(surface, field)[&1]})

  @impl Phoenix.LiveView
  def handle_info({:checked, asset}, socket) do
    if MapSet.member?(socket.assigns.shown_assets, asset),
      do: {:noreply, assign(socket, :standing, rows_standing(socket.assigns.surface))},
      else: {:noreply, socket}
  end

  def handle_info({:presentation, subject}, socket) do
    if MapSet.member?(Pictures.subjects(socket.assigns.pictures), subject),
      do:
        {:noreply,
         assign(socket, :pictures, pictures(socket.assigns.live_action, socket.assigns.surface))},
      else: {:noreply, socket}
  end

  def handle_info({:selection, {:done, said, change}}, socket),
    do:
      {:noreply,
       socket |> drawn_again() |> assign(acted: {:done, said}, announcement: said, undo: change)}

  def handle_info({:selection, {:checking, said}}, socket),
    do:
      {:noreply,
       socket |> drawn_again() |> assign(acted: {:checking, said}, announcement: said, undo: nil)}

  def handle_info({:selection, {:refused, said}}, socket),
    do: {:noreply, assign(socket, acted: {:done, said}, announcement: said, undo: nil)}

  def handle_info({:selection, {:proposed, pair}}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/findings?pair=#{pair}")}

  defp parsed(:search, params), do: Query.parse_search(params)
  defp parsed(mode, params), do: Query.parse(Atom.to_string(mode), params)

  @impl Phoenix.LiveView
  def handle_event("play", %{"res" => id}, socket) do
    %{work_id: work_id, category: category} = opened(socket.assigns.surface, id)

    if Surfaces.watched?(category),
      do: {:noreply, push_navigate(socket, to: ~p"/works/#{work_id}/play?playing=true")},
      else: {:noreply, sounded(socket, work_id)}
  end

  def handle_event("dismiss", %{"res" => id}, socket) do
    %{surface: surface, principal_id: principal_id} = socket.assigns

    unless surface.continue != nil and id in surface.entries,
      do: raise(ArgumentError, "#{id} is not a row of Continue")

    {:ok, _dismissal} = Consumption.dismiss(principal_id, id)
    at = Enum.find_index(surface.entries, &(&1 == id))
    socket = drawn_again(socket)

    focused =
      case socket.assigns.surface.entries do
        [] -> "surface-heading"
        entries -> "row-#{Enum.at(entries, at) || List.last(entries)}"
      end

    {:noreply, push_event(socket, "focus-entry", %{id: focused})}
  end

  def handle_event("toggle-facet", %{"axis" => axis, "choice" => value}, socket) do
    query = socket.assigns.surface.query

    unless {axis, value} in offered_toggles(socket.assigns.surface),
      do: raise(ArgumentError, "#{value} is not a value this surface offers on #{axis}")

    toggled =
      if value in Query.on(query, axis),
        do: Query.widen(query, axis, value),
        else: Query.narrow(query, axis, value)

    {:noreply, push_patch(socket, to: Chrome.address(toggled))}
  end

  def handle_event("remove-facet", %{"axis" => axis, "choice" => value}, socket) do
    query = socket.assigns.surface.query

    unless {axis, value} in Query.narrowings(query),
      do: raise(ArgumentError, "#{value} on #{axis} is not something this surface is narrowed by")

    {:noreply, push_patch(socket, to: Chrome.address(Query.widen(query, axis, value)))}
  end

  def handle_event("remove-term", _params, %{assigns: %{surface: %{query: %{term: nil}}}}),
    do: raise(ArgumentError, "this surface searches for nothing, so there is no term to remove")

  def handle_event("remove-term", _params, socket) do
    query = socket.assigns.surface.query

    {:noreply, push_patch(socket, to: Chrome.address(Query.search(query, nil)))}
  end

  def handle_event("every-kind", _params, socket),
    do: {:noreply, assign(socket, :every_kind, true)}

  def handle_event("selecting", _params, %{assigns: %{selecting: true}} = socket),
    do: {:noreply, assign(socket, selecting: false, selected: [], acted: nil, undo: nil)}

  def handle_event("selecting", _params, socket),
    do: {:noreply, assign(socket, :selecting, true)}

  def handle_event("select", %{"res" => res}, socket) do
    unless res in socket.assigns.surface.entries,
      do: raise(ArgumentError, "#{res} is not a row shown")

    selected = socket.assigns.selected

    selected =
      if res in selected,
        do: List.delete(selected, res),
        else: Enum.filter(socket.assigns.surface.entries, &(&1 in [res | selected]))

    {:noreply, assign(socket, selected: selected, acted: nil, undo: nil)}
  end

  def handle_event("select-all", _params, socket) do
    entries = socket.assigns.surface.entries
    selected = if socket.assigns.selected == entries, do: [], else: entries

    {:noreply, assign(socket, selected: selected, acted: nil, undo: nil)}
  end

  def handle_event("clear", _params, socket),
    do: {:noreply, assign(socket, selected: [], acted: nil, undo: nil)}

  def handle_event("undo-selection", _params, %{assigns: %{undo: nil}}),
    do: raise(ArgumentError, "nothing done here is offered to be undone")

  def handle_event("undo-selection", _params, socket),
    do: {:noreply, undone(socket, socket.assigns.undo)}

  def handle_event("undo-change", %{"change" => id}, socket) do
    unless Enum.any?(socket.assigns.changed, &(&1.id == id and &1.standing == :undoable)),
      do: raise(ArgumentError, "#{id} is not a change this surface offers to undo")

    {:noreply, undone(socket, id)}
  end

  defp opened(%{continue: %{} = continue}, id) do
    %{work: work, category: category} = Map.fetch!(continue, id)
    %{work_id: work, category: category}
  end

  defp opened(surface, id), do: %{work_id: id, category: surface.categories[id]}

  defp sounded(%{assigns: %{device_id: nil}} = socket, _work_id),
    do: put_flash(socket, :error, unenrolled())

  defp sounded(%{assigns: assigns} = socket, work_id) do
    case Playback.play(assigns.principal_id, assigns.device_id, work_id, assigns.profile) do
      :ok ->
        :ok = TransportLive.announce(assigns.principal_id)
        socket

      {:error, {:not_played, category}} ->
        put_flash(socket, :error, not_played(category))
    end
  end

  defp undone(socket, change) do
    said =
      case Bulk.undo(socket.assigns.principal_id, change) do
        {:ok, works} ->
          "Undone on #{Words.number(length(works))}"

        {:error, {:changed_since, work}} ->
          "#{Words.isolated(name_of(socket.assigns, work))} was changed since · nothing put back"

        {:error, {:gone, _work}} ->
          "One since removed or made one with another · nothing put back"

        {:error, :undone} ->
          "Already undone"
      end

    socket |> drawn_again() |> assign(acted: {:done, said}, announcement: said, undo: nil)
  end

  defp drawn_again(socket) do
    %{surface: %{query: query}, principal_id: principal, profile: profile, window: window} =
      socket.assigns

    surface = Browse.surface(query, principal, profile, window)

    socket
    |> assign(
      surface: surface,
      standing: rows_standing(surface),
      shown_assets: shown_assets(surface),
      pictures: pictures(socket.assigns.live_action, surface),
      changed: changed(surface, socket.assigns)
    )
    |> assign(:selected, Enum.filter(socket.assigns.selected, &(&1 in surface.entries)))
  end

  defp name_of(%{surface: surface, profile: profile}, work) do
    case surface.names do
      %{^work => name} ->
        name

      %{} ->
        work
        |> List.wrap()
        |> Resolution.resolve_many(profile)
        |> Map.fetch!(work)
        |> Map.fetch!(:nomen_string)
    end
  end

  defp acted_glyph({:checking, _said}), do: "hero-arrow-path-mini"
  defp acted_glyph({:done, _said}), do: "hero-information-circle-mini"

  defp change_said(%{said: %{field: :issued, value: date}, works: works}),
    do: "Set the date #{Words.date(date)} on #{Words.number(length(works))}"

  defp change_said(%{said: %{value: name}, works: works}),
    do: "Named #{Words.isolated(name)} on #{Words.number(length(works))}"

  defp change_day(%{made_at: at}), do: Calendar.strftime(at, "%-d %B %Y")

  defp change_stopped({:changed_since, work}, surface, profile),
    do:
      "#{Words.isolated(name_of(%{surface: surface, profile: profile}, work))} was changed since"

  defp change_stopped({:gone, _work}, _surface, _profile),
    do: "One since removed or made one with another"

  defp unenrolled, do: "Not enrolled"

  defp not_played(category),
    do: "#{Surfaces.category_icon(category).one} · not a playable kind"

  defp refused({:unknown_category, value}),
    do: "No kind called #{value}"

  defp refused({:not_a_year, value}),
    do: "#{value} is not a year"

  defp refused({:not_a_day, value}),
    do: "#{value} is not a day"

  defp refused({:unknown_mode, mode}),
    do: "No mode called #{mode}"

  defp refused({:inert_axis, axis}),
    do: "No narrowing by #{axis}"

  defp refused({:not_looked, value}),
    do: "Looked at: no choice called #{value}"

  defp refused({:no_absence, "person"}),
    do: "No narrowing to nobody credited"

  defp refused({:not_a_window, value}),
    do: "#{value} is not a count"

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@findings}
      mode={mode_of(@live_action, @surface)}
      announcement={@announcement}
      query={@surface && @surface.query}
      labels={if @surface, do: @surface.labels, else: %{}}
      socket={@socket}
      transport={@transport}
    >
      <div
        :if={@live_action == :search}
        id="search"
        class="mx-auto w-full max-w-[70rem] px-4 py-8 sm:px-8"
      >
        <Layouts.flash_group flash={@flash} />
        <.results
          :if={@surface}
          surface={@surface}
          pictures={@pictures}
          device_id={@device_id}
        />
      </div>

      <div
        :if={@live_action != :search}
        id="browse"
        class="mx-auto w-full max-w-[70rem] px-4 py-8 sm:px-8"
      >
        <Layouts.flash_group flash={@flash} />

        <.doors
          :if={@surface && gateway?(@surface)}
          surface={@surface}
          every_kind={@every_kind}
          recent={@recent}
        />
        <.spine :if={@surface && spine?(@surface)} surface={@surface} />
        <.agents :if={@surface && agents?(@surface)} surface={@surface} />
        <.atlas :if={@surface && places?(@surface)} surface={@surface} mapped={@mapped} />
        <.rows
          :if={@surface && listed?(@surface)}
          surface={@surface}
          pictures={@pictures}
          selected={@selected}
          selecting={@selecting or @selected != []}
          standing={@standing}
          acted={@acted}
          undo={@undo}
          changed={Enum.reject(@changed, &(&1.id == @undo))}
          principal_id={@principal_id}
          principal_name={@principal_name}
          device_id={@device_id}
          profile={@profile}
        />
      </div>
    </Chrome.shell>
    """
  end

  defp mode_of(:search, %{query: query}), do: query.mode
  defp mode_of(:search, nil), do: "everything"
  defp mode_of(mode, _surface), do: Atom.to_string(mode)

  defp gateway?(surface), do: surface.query.mode == "everything" and not narrowed?(surface)
  defp spine?(surface), do: surface.query.mode == "time" and not narrowed?(surface)
  defp agents?(surface), do: surface.query.mode == "people" and not narrowed?(surface)
  defp places?(surface), do: surface.query.mode == "places" and not narrowed?(surface)

  defp listed?(surface) do
    not gateway?(surface) and not spine?(surface) and not agents?(surface) and
      not places?(surface)
  end

  defp narrowed?(surface), do: Query.narrowed?(surface.query)

  attr :surface, :map, required: true
  attr :every_kind, :boolean, required: true
  attr :recent, :map, required: true, doc: "what arrived most recently, with its pictures"

  defp doors(assigns) do
    ~H"""
    <header class="mb-8">
      <h1 class="text-title-sm font-semibold text-on-surface-strong">Home</h1>
      <p class="mt-1 text-body-sm text-on-surface-muted">
        {Enum.join(standing(@surface), " · ")}
      </p>
    </header>

    <div class="flex flex-col gap-10">
      <.recent recent={@recent} />
      <.kinds
        facet={@surface.facets["category"]}
        query={@surface.query}
        whole={@surface.catalogue}
        every={@every_kind}
      />
      <.decades facet={@surface.facets["decade"]} />
      <.people
        facet={@surface.facets["person"]}
        labels={@surface.labels}
        places={@surface.facets["place"]}
        total={@surface.total}
      />
      <.unfinished doors={@surface.unfinished} />
      <.inert_axes facets={@surface.facets} heading="h2" />
    </div>
    """
  end

  attr :recent, :map, required: true

  defp recent(assigns) do
    ~H"""
    <section
      :if={@recent.surface.entries != []}
      id="recent"
      aria-labelledby="recent-heading"
      class="flex flex-col gap-3"
    >
      <div class="flex items-baseline justify-between gap-4">
        <h2 id="recent-heading" class="text-body-md font-semibold text-on-surface-strong">
          Recently added
        </h2>
        <.link
          id="recent-all"
          navigate={~p"/recently-added"}
          class="inline-flex min-h-control-height items-center text-body-sm text-on-surface-muted hover:text-on-surface-strong"
        >
          All {@recent.surface.total}
        </.link>
      </div>

      <ul class="grid grid-cols-4 gap-4 lg:grid-cols-8">
        <li :for={id <- @recent.surface.entries} class="min-w-0">
          <.link
            id={"recent-#{id}"}
            navigate={Members.path(%{work_id: id, category: @recent.surface.categories[id]})}
            class="group flex min-w-0 flex-col gap-1.5"
          >
            <span class={[
              "flex aspect-[2/3] items-center justify-center overflow-hidden rounded-md",
              "border-[length:var(--sys-border-width-component)] border-border-component",
              "bg-surface-raised group-hover:border-border-strong"
            ]}>
              <Picture.picture id={"recent-picture-#{id}"} picture={@recent.pictures[id]}>
                <.icon
                  name={glyph(mark(@recent.surface.categories[id]))}
                  class={ink(mark(@recent.surface.categories[id]))}
                />
              </Picture.picture>
            </span>
            <span dir="auto" class="line-clamp-2 break-words text-body-sm text-on-surface-strong">
              <bdi>{Map.fetch!(@recent.surface.names, id)}</bdi><span
                :if={@recent.surface.alike[id]}
                class="text-on-surface-muted"
              > (<bdi>{@recent.surface.alike[id]}</bdi>)</span>
            </span>
            <span class="truncate text-caption text-on-surface-muted">
              {one_of(mark(@recent.surface.categories[id]))}
            </span>
          </.link>
        </li>
      </ul>
    </section>
    """
  end

  defp one_of(:unkinded), do: Chrome.absent("category")
  defp one_of(mark), do: mark.one

  defp recorded({:available, values}), do: Enum.reject(values, &(elem(&1, 0) == Entries.none()))
  defp recorded({:inert, _why}), do: []

  defp recording_none({:available, values}) do
    Enum.find_value(values, 0, fn {value, count} -> value == Entries.none() && count end)
  end

  defp recording_none({:inert, _why}), do: 0

  defp standing(surface) do
    ["#{surface.total} #{holdings(surface.total)}"] ++
      extent_said(surface.bytes) ++ acquired_said(surface.first_acquired)
  end

  defp extent_said(0), do: []
  defp extent_said(bytes), do: [room(bytes)]

  defp acquired_said(nil), do: []

  defp acquired_said(at),
    do: ["first acquired #{Calendar.strftime(at, "%-d %B %Y")}"]

  @units ~w(bytes kB MB GB TB)

  defp room(bytes), do: room(bytes / 1, @units)

  defp room(size, [unit]), do: "#{Float.round(size, 1)} #{unit}"
  defp room(size, [unit | _larger]) when size < 1000, do: "#{Float.round(size, 1)} #{unit}"
  defp room(size, [_unit | larger]), do: room(size / 1000, larger)

  attr :surface, :map, required: true

  defp spine(assigns) do
    ~H"""
    <header class="mb-8">
      <h1 class="text-title-sm font-semibold text-on-surface-strong">{showing(@surface)}</h1>
      <p class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@surface.total}</span>
        of {@surface.catalogue} {holdings(@surface.catalogue)}
      </p>
    </header>

    <.decades facet={@surface.facets["decade"]} at={~p"/time"} />
    """
  end

  attr :surface, :map, required: true

  defp agents(assigns) do
    assigns = assign(assigns, :values, offered(assigns.surface.facets["person"]))

    ~H"""
    <header class="mb-8">
      <h1 class="text-title-sm font-semibold text-on-surface-strong">{showing(@surface)}</h1>
      <p class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{length(@values)}</span>
        {agents_said(length(@values))} credited across {@surface.catalogue}
        {holdings(@surface.catalogue)}
      </p>
    </header>

    <ul :if={@values != []} class="flex flex-col divide-y divide-border-subtle">
      <li :for={{id, count} <- @values}>
        <.link
          id={"people-list-#{id}"}
          navigate={at(@surface.agents[id], id)}
          class="flex min-h-control-height items-center gap-3 py-3 hover:bg-fill-subtle-strong"
        >
          <.icon name="hero-user-mini" class="shrink-0 text-on-surface-muted" />
          <span dir="auto" class="grow truncate text-body-md text-on-surface-strong">
            {Map.fetch!(@surface.labels, id)}
          </span>
          <span class="shrink-0 font-mono text-caption text-on-surface-muted">{count}</span>
        </.link>
      </li>
    </ul>

    <p :if={@values == []} class="text-body-md text-on-surface-muted">
      No one credited
    </p>

    <p :if={@surface.uncredited > 0} class="mt-6 text-body-sm text-on-surface-muted">
      {@surface.uncredited} {holdings(@surface.uncredited)} with nobody credited
    </p>
    """
  end

  defp agents_said(1), do: "person"
  defp agents_said(_many), do: "people"

  attr :surface, :map, required: true
  attr :mapped, :map, required: true

  defp atlas(assigns) do
    facet = assigns.surface.facets["place"]

    assigns =
      assign(assigns,
        values: offered(facet),
        unplaced: recording_none(facet),
        made: assigns.surface.catalogue - recording_none(facet),
        frame: frame(assigns.mapped.placed)
      )

    ~H"""
    <header class="mb-8">
      <h1 class="text-title-sm font-semibold text-on-surface-strong">{showing(@surface)}</h1>
      <p id="places-said" class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{length(@values)}</span>
        {places_said(length(@values))} · {@made} of {@surface.catalogue}
        {holdings(@surface.catalogue)} with a place
      </p>
    </header>

    <figure :if={@mapped.placed != []} id="places-map" class="mb-8 flex flex-col gap-2">
      <svg
        viewBox={@frame}
        role="img"
        aria-labelledby="places-map-caption"
        preserveAspectRatio="xMidYMid meet"
        class={[
          "aspect-[2/1] w-full rounded-md bg-surface-base",
          "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}
      >
        <path
          d={World.land()}
          vector-effect="non-scaling-stroke"
          class="fill-fill-subtle-strong stroke-border-strong"
          stroke-width="1"
        />
        <path
          d={World.lakes()}
          vector-effect="non-scaling-stroke"
          class="fill-surface-base stroke-border-strong"
          stroke-width="1"
        />
        <circle
          :for={place <- @mapped.placed}
          id={"places-map-#{place.place_id}"}
          cx={place.longitude}
          cy={-place.latitude}
          r={marker(@frame)}
          vector-effect="non-scaling-stroke"
          class="fill-class-image stroke-surface-base"
          stroke-width="2"
        />
      </svg>
      <figcaption id="places-map-caption" class="text-body-sm text-on-surface-muted">
        {drawn_said(@mapped)}
      </figcaption>
    </figure>

    <ul :if={@values != []} id="places-list" class="flex flex-col divide-y divide-border-subtle">
      <li :for={{id, count} <- @values}>
        <.link
          id={"places-list-#{id}"}
          patch={~p"/places?#{%{place: id}}"}
          class="flex min-h-control-height items-center gap-3 py-3 hover:bg-fill-subtle-strong"
        >
          <.icon name="hero-map-pin-mini" class="shrink-0 text-on-surface-muted" />
          <span dir="auto" class="grow truncate text-body-md text-on-surface-strong">
            {Map.fetch!(@surface.labels, id)}
          </span>
          <span class="shrink-0 font-mono text-caption text-on-surface-muted">{count}</span>
        </.link>
      </li>
    </ul>

    <p :if={@values == []} class="text-body-md text-on-surface-muted">
      No places recorded
    </p>

    <p :if={@unplaced > 0} class="mt-6 text-body-sm text-on-surface-muted">
      <.link
        id="places-none"
        patch={~p"/places?#{%{place: Entries.none()}}"}
        class="underline decoration-border-strong underline-offset-4"
      >
        {@unplaced} {holdings(@unplaced)}
      </.link>
      with no place recorded
    </p>
    """
  end

  defp places_said(1), do: "place"
  defp places_said(_many), do: "places"

  defp drawn_said(%{placed: [_one], unplaced: []}), do: "1 place"

  defp drawn_said(%{placed: placed, unplaced: []}), do: "#{length(placed)} places"

  defp drawn_said(%{placed: placed, unplaced: unplaced}) do
    "#{length(placed)} of #{length(placed) + length(unplaced)} places · " <>
      "#{length(unplaced)} with no known position"
  end

  @least_span 24.0

  defp frame([]), do: "-180 -90 360 180"

  defp frame(placed) do
    {west, east} = placed |> Enum.map(& &1.longitude) |> Enum.min_max()
    {south, north} = placed |> Enum.map(& &1.latitude) |> Enum.min_max()

    wide = max(max(east - west, @least_span) * 1.4, 2 * max(north - south, @least_span / 2) * 1.4)
    width = min(wide, 360.0)
    height = width / 2

    x = ((west + east) / 2 - width / 2) |> max(-180.0) |> min(180.0 - width)
    y = (-(south + north) / 2 - height / 2) |> max(-90.0) |> min(90.0 - height)

    Enum.map_join([x, y, width, height], " ", &Float.round(&1 / 1, 3))
  end

  defp marker(frame) do
    [_x, _y, width, _height] = frame |> String.split(" ") |> Enum.map(&String.to_float/1)

    Float.round(width / 120, 3)
  end

  defp at(kind, id), do: "/#{Map.fetch!(Native.paths(), kind)}/#{id}"

  attr :facet, :any, required: true
  attr :at, :string, default: "/everything"

  defp decades(assigns) do
    values = Enum.sort(recorded(assigns.facet))
    most = values |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)

    assigns =
      assigns
      |> assign(:values, values)
      |> assign(:most, most)
      |> assign(:undated, recording_none(assigns.facet))

    decade_band(assigns)
  end

  defp decade_band(%{values: []} = assigns) do
    ~H"""
    <section aria-labelledby="decades-heading">
      <h2 id="decades-heading" class="text-body-md font-semibold text-on-surface-strong">
        By decade
      </h2>
      <p class="mt-3 text-body-md text-on-surface-muted">
        No dates recorded
      </p>
      <.link
        :if={@undated > 0}
        id="decade-none"
        patch={"#{@at}?#{URI.encode_query(decade: Entries.none())}"}
        class={["mt-3 inline-flex", chip()]}
      >
        <span class="text-on-surface-muted">{Chrome.absent("decade")}</span>
        <span class="font-mono text-caption text-on-surface-muted">{@undated}</span>
      </.link>
    </section>
    """
  end

  defp decade_band(assigns) do
    ~H"""
    <section aria-labelledby="decades-heading">
      <h2 id="decades-heading" class="text-body-md font-semibold text-on-surface-strong">
        By decade
      </h2>
      <ul class="mt-3 flex items-end gap-2 overflow-x-auto pb-1">
        <li :for={{value, count} <- @values} class="flex min-w-12 shrink-0 grow basis-0 flex-col">
          <.link
            id={"decade-#{value}"}
            patch={"#{@at}?#{URI.encode_query(decade: value)}"}
            class="group flex flex-col gap-2"
          >
            <span class="flex h-24 items-end" aria-hidden="true">
              <span
                class={[
                  "block w-full rounded-sm bg-fill-subtle",
                  "group-hover:bg-fill-subtle-strong"
                ]}
                style={"height: #{height(count, @most)}%"}
              >
              </span>
            </span>
            <span class="whitespace-nowrap text-body-sm text-on-surface-strong">{value}</span>
            <span class="font-mono text-caption text-on-surface-muted">{count}</span>
          </.link>
        </li>

        <li
          :if={@undated > 0}
          class={[
            "flex w-20 shrink-0 flex-col ps-3",
            "border-s-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <.link
            id="decade-none"
            patch={"#{@at}?#{URI.encode_query(decade: Entries.none())}"}
            class="group flex flex-col gap-2"
          >
            <span class="flex h-24 items-end" aria-hidden="true">
              <span
                class="block w-full rounded-sm bg-fill-subtle group-hover:bg-fill-subtle-strong"
                style={"height: #{height(@undated, @most)}%"}
              >
              </span>
            </span>
            <span class="truncate text-body-sm text-on-surface-muted">{Chrome.absent("decade")}</span>
            <span class="font-mono text-caption text-on-surface-muted">{@undated}</span>
          </.link>
        </li>
      </ul>
    </section>
    """
  end

  defp height(count, most), do: count |> share(most) |> max(4) |> min(100)

  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture"
  attr :selected, :list, required: true
  attr :selecting, :boolean, required: true
  attr :standing, :map, required: true

  attr :acted, :any,
    default: nil,
    doc: "what the last action did"

  attr :undo, :any, default: nil, doc: "the change just made, where it can be undone"
  attr :changed, :list, default: [], doc: "the changes made here before it, not undone"
  attr :principal_id, :string, required: true
  attr :principal_name, :string, default: nil
  attr :device_id, :string, default: nil, doc: "the device this page is open on"
  attr :profile, :any, required: true

  defp rows(assigns) do
    assigns = assign(assigns, :latest, latest_of(assigns.surface))

    ~H"""
    <header class="mb-6 flex flex-wrap items-start justify-between gap-4">
      <div class="flex min-w-0 flex-col gap-1">
        <h1
          id="surface-heading"
          tabindex="-1"
          class="text-title-sm font-semibold text-on-surface-strong"
        >
          {showing(@surface)}{made_when(@surface.query)}
        </h1>
        <p id="rows-standing" class="text-body-sm text-on-surface-muted">
          <span class="text-on-surface-strong">{@surface.total}</span>
          of {@surface.catalogue} {holdings(@surface.catalogue)}
          <span :if={uncredited_said?(@surface)}>
            · {@surface.uncredited} with nobody credited
          </span>
          · {in_order(@surface.query.mode)}
        </p>
      </div>

      <.button
        :if={@surface.entries != []}
        type="button"
        id="select-toggle"
        phx-click="selecting"
        aria-pressed={to_string(@selecting)}
        variant="subtle"
        class="group aria-pressed:border-border-strong aria-pressed:bg-fill-subtle-strong"
      >
        <.icon name="hero-check-circle-mini" class="hidden group-aria-pressed:block" /> Select
      </.button>
    </header>

    <div
      :if={@acted}
      id="selection-notice"
      class={[
        "mb-3 flex flex-wrap items-center gap-x-3 gap-y-2 rounded-md bg-surface-subtle px-4 py-3",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <p class="flex min-w-0 grow items-start gap-3 text-body-md text-on-surface-strong">
        <.icon name={acted_glyph(@acted)} class="mt-0.5 shrink-0 text-on-surface-muted" />
        <span class="min-w-0">{elem(@acted, 1)}</span>
      </p>
      <.button
        :if={@undo}
        type="button"
        id="selection-undo"
        phx-click="undo-selection"
        variant="subtle"
      >
        Undo
      </.button>
    </div>

    <section
      :if={@changed != []}
      id="changed-together"
      aria-labelledby="changed-together-heading"
      class="mb-3 flex flex-col"
    >
      <h2
        id="changed-together-heading"
        class="text-body-sm font-semibold text-on-surface-muted"
      >
        Changed together
      </h2>
      <ul class="flex flex-col">
        <li
          :for={change <- @changed}
          id={"changed-#{change.id}"}
          class={[
            "flex min-h-control-height flex-wrap items-center gap-x-3 gap-y-1 py-1",
            "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <p id={"changed-#{change.id}-said"} class="min-w-0 grow text-body-sm">
            <span class="text-on-surface-strong">{change_said(change)}</span>
            <span class="text-on-surface-muted">· {change.by}, {change_day(change)}</span>
          </p>
          <.button
            :if={change.standing == :undoable}
            type="button"
            id={"changed-#{change.id}-undo"}
            phx-click="undo-change"
            phx-value-change={change.id}
            aria-labelledby={"changed-#{change.id}-undo changed-#{change.id}-said"}
            variant="subtle"
          >
            Undo
          </.button>
          <p
            :if={change.standing != :undoable}
            id={"changed-#{change.id}-why"}
            class="text-body-sm text-on-surface-muted"
          >
            {change_stopped(change.standing, @surface, @profile)}
          </p>
        </li>
      </ul>
    </section>

    <div :if={@surface.entries != []} class="flex flex-col gap-3">
      <.live_component
        :if={@selected != []}
        module={SelectionBar}
        id="selection"
        selected={@selected}
        names={@surface.names}
        address={Chrome.address(@surface.query)}
        principal_id={@principal_id}
        principal_name={@principal_name}
        profile={@profile}
      />

      <.latest
        :if={@latest}
        res={@latest}
        at={@surface |> opened(@latest) |> Members.path()}
        left_off={Map.fetch!(@surface.continue, @latest)}
        device_id={@device_id}
        name={Map.fetch!(@surface.names, @latest)}
        category={@surface.categories[@latest]}
        members={@surface.members[@latest]}
        credited={@surface.credited[@latest] || []}
        picture={@pictures[@latest]}
        format={@surface.formats[@latest]}
        in_sets={Map.get(@surface.in_sets, @latest, [])}
        position={position(1, @surface)}
        selecting={@selecting}
        selected={@latest in @selected}
        standing={Map.get(@standing, @latest)}
        plays?={plays?(@surface, @latest)}
        alike={@surface.alike[@latest]}
        opens={opened(@surface, @latest).category}
        accent={@selected == []}
      />

      <div :if={gridded?(@surface)} class="flex flex-col gap-3">
        <.select_all :if={@selecting} surface={@surface} selected={@selected} />
        <.grid
          surface={@surface}
          pictures={@pictures}
          selected={@selected}
          selecting={@selecting}
          standing={@standing}
        />
      </div>

      <section
        :if={not gridded?(@surface) and listed_after(@surface, @latest) != []}
        id="rows-list"
        aria-labelledby={@latest && "rows-earlier-heading"}
        class={[
          "rounded-md bg-surface-raised",
          "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}
      >
        <div
          :if={@latest}
          class={[
            "flex items-baseline gap-2 px-4 py-3",
            "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <h2 id="rows-earlier-heading" class="text-body-md font-semibold text-on-surface-strong">
            Earlier
          </h2>
          <span class="text-caption tabular-nums text-on-surface-muted">
            {length(listed_after(@surface, @latest))}
          </span>
        </div>

        <.select_all :if={@selecting} surface={@surface} selected={@selected} />

        <ol class="flex flex-col divide-y divide-border-subtle">
          <li :for={{id, at} <- listed_after(@surface, @latest)}>
            <.row
              res={id}
              at={@surface |> opened(id) |> Members.path()}
              plays?={plays?(@surface, id)}
              left_off={@surface.continue && Map.fetch!(@surface.continue, id)}
              device_id={@device_id}
              name={Map.fetch!(@surface.names, id)}
              category={@surface.categories[id]}
              members={@surface.members[id]}
              credited={@surface.credited[id] || []}
              picture={@pictures[id]}
              format={@surface.formats[id]}
              alike={@surface.alike[id]}
              in_sets={Map.get(@surface.in_sets, id, [])}
              position={position(at, @surface)}
              selectable={@selecting}
              selected={id in @selected}
              standing={Map.get(@standing, id)}
            />
          </li>
        </ol>
      </section>

      <.further id="rows-further" surface={@surface} />
    </div>

    <p :if={@surface.entries == []} id="rows-none" class="text-body-md text-on-surface-muted">
      {none_listed(@surface.query)}
    </p>

    <.facet_groups
      :if={@surface.entries != [] or narrowed?(@surface)}
      surface={@surface}
    />
    """
  end

  defp latest_of(%{query: %{mode: "continue"}, entries: [first | _rest]} = surface),
    do: if(gridded?(surface), do: nil, else: first)

  defp latest_of(_surface), do: nil

  defp listed_after(surface, nil), do: Enum.with_index(surface.entries, 1)
  defp listed_after(surface, _latest), do: surface.entries |> Enum.with_index(1) |> Enum.drop(1)

  attr :surface, :map, required: true
  attr :selected, :list, required: true

  defp select_all(assigns) do
    ~H"""
    <label
      for="select-all"
      class={[
        "flex min-h-control-height cursor-pointer items-center gap-2 pe-4 text-body-sm text-on-surface-muted",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <span class="flex size-12 shrink-0 items-center justify-center">
        <input
          type="checkbox"
          id="select-all"
          phx-click="select-all"
          checked={@selected == @surface.entries}
          class="size-6 accent-[color:var(--sys-color-border-strong)]"
        />
      </span>
      Select all {length(@surface.entries)}
    </label>
    """
  end

  attr :res, :string, required: true
  attr :at, :string, required: true
  attr :left_off, :map, required: true
  attr :device_id, :string, default: nil
  attr :name, :string, required: true
  attr :category, :string, default: nil
  attr :members, :integer, default: nil
  attr :credited, :list, default: []
  attr :picture, :map, default: nil
  attr :format, :string, default: nil
  attr :in_sets, :list, default: []
  attr :position, :string, required: true
  attr :selecting, :boolean, required: true
  attr :selected, :boolean, required: true
  attr :standing, :any, default: nil
  attr :plays?, :boolean, required: true
  attr :alike, :string, default: nil
  attr :opens, :string, required: true, doc: "the category of what the card opens"

  attr :accent, :boolean,
    required: true,
    doc: "whether the card carries the surface's one accent action"

  defp latest(assigns) do
    assigns =
      assign(assigns,
        mark: mark(assigns.category),
        verb: if(assigns.left_off.position, do: "Resume", else: Members.verb(assigns.opens)),
        variant: if(assigns.accent, do: "primary", else: "strong")
      )

    ~H"""
    <section
      id={"latest-#{@res}"}
      aria-labelledby={"row-#{@res}"}
      class={[
        "mb-6 flex flex-wrap gap-6 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        @selected && "outline-[length:var(--sys-border-width-component)] outline-border-strong"
      ]}
    >
      <label
        :if={@selecting}
        for={"select-#{@res}"}
        class="-m-2 flex size-12 shrink-0 cursor-pointer items-center justify-center self-start"
      >
        <input
          type="checkbox"
          id={"select-#{@res}"}
          phx-click="select"
          phx-value-res={@res}
          checked={@selected}
          class="size-6 accent-[color:var(--sys-color-border-strong)]"
        />
        <span class="sr-only">Select <bdi>{@name}</bdi></span>
      </label>

      <span class="flex aspect-[2/3] w-24 shrink-0 items-center justify-center overflow-hidden rounded-sm bg-surface-overlay">
        <Picture.picture id={"cover-#{@res}"} picture={@picture}>
          <.icon name={glyph(@mark)} class={ink(@mark)} />
        </Picture.picture>
      </span>

      <div class="flex min-w-0 grow basis-[18rem] flex-col gap-1">
        <h2 class="text-title-sm font-semibold text-on-surface-strong">
          <.link id={"row-#{@res}"} navigate={@at} aria-describedby={"position-of-#{@res}"}>
            <bdi>{@name}</bdi><span :if={@alike} class="font-normal text-on-surface-muted"> (<bdi>{@alike}</bdi>)</span>
          </.link>
        </h2>
        <span class="truncate text-body-sm text-on-surface-muted">
          {said(@in_sets, @credited, @mark, @members, @format)}
        </span>
        <LeftOff.lines
          id={"left-off-#{@res}"}
          entry={@left_off}
          holding={@category}
          device_id={@device_id}
        />
        <span id={"position-of-#{@res}"} class="sr-only">{@position}</span>

        <div class="mt-3 flex flex-wrap items-center gap-2">
          <.button
            :if={@plays?}
            id={"play-#{@res}"}
            type="button"
            phx-click="play"
            phx-value-res={@res}
            aria-label={"#{@verb} #{Words.isolated(@name)}"}
            variant={@variant}
          >
            <.icon name="hero-play-mini" /> {@verb}
          </.button>
          <.button :if={!@plays?} id={"resume-#{@res}"} navigate={@at} variant={@variant}>
            {@verb}
          </.button>
          <Standing.badge :if={@standing} id={"standing-#{@res}"} standing={@standing} />
          <button
            type="button"
            id={"dismiss-#{@res}"}
            phx-click="dismiss"
            phx-value-res={@res}
            aria-label={"Dismiss #{Words.isolated(@name)}"}
            class={[
              "min-h-control-height min-w-control-height flex shrink-0 items-center justify-center",
              "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong"
            ]}
          >
            <.icon name="hero-x-mark-mini" />
          </button>
        </div>
      </div>
    </section>
    """
  end

  defp none_listed(query) do
    if Query.narrowed?(query),
      do: "No matches",
      else: none_in(query.mode)
  end

  defp none_in("continue"), do: "Nothing part way through"
  defp none_in("recently_added"), do: "Nothing held"
  defp none_in("sets"), do: "No sets"

  @grouped [
    {"category", "Kind"},
    {"decade", "Decade"},
    {"person", "Credited"},
    {"place", "Place"}
  ]

  attr :surface, :map, required: true

  defp facet_groups(assigns) do
    assigns = assign(assigns, :grouped, @grouped)

    ~H"""
    <section class="mt-10" aria-labelledby="further-heading">
      <h2 id="further-heading" class="mb-3 text-body-md font-semibold text-on-surface-strong">
        Narrow
      </h2>
      <div class="flex flex-col gap-6">
        <div
          :for={{axis, heading} <- @grouped}
          id={"facet-#{axis}"}
          role="group"
          aria-labelledby={"facet-#{axis}-heading"}
        >
          <h3 id={"facet-#{axis}-heading"} class="text-body-md font-semibold text-on-surface-strong">
            {heading}
          </h3>
          <ul :if={recorded(@surface.facets[axis]) != []} class="mt-2 flex flex-wrap gap-2">
            <li :for={{value, count} <- toggles(axis, @surface.facets[axis], @surface.query)}>
              <button
                type="button"
                id={"facet-#{axis}-#{value}"}
                phx-click="toggle-facet"
                phx-value-axis={axis}
                phx-value-choice={value}
                aria-pressed={to_string(value in Query.on(@surface.query, axis))}
                class={toggle_face(value in Query.on(@surface.query, axis))}
              >
                <.icon
                  :if={value in Query.on(@surface.query, axis)}
                  name="hero-check-circle-micro"
                />
                <span
                  dir={(axis in ["person", "place"] and value != Entries.none()) && "auto"}
                  class={[value == Entries.none() && "text-on-surface-muted"]}
                >
                  {toggle_label(axis, value, @surface.labels)}
                </span>
                <span class="font-mono text-caption text-on-surface-muted">{count}</span>
              </button>
            </li>
          </ul>
          <p
            :if={recorded(@surface.facets[axis]) == []}
            class="mt-2 text-body-sm text-on-surface-muted"
          >
            {nothing_on(axis)}
          </p>
        </div>
      </div>
      <div class="mt-6 flex flex-col gap-6">
        <.inert_axes facets={@surface.facets} heading="h3" />
      </div>
    </section>
    """
  end

  defp toggles(axis, facet, query) do
    values = recorded(facet)
    none = recording_none(facet)
    pressed = Query.on(query, axis)

    ordered =
      if axis == "decade",
        do: Enum.sort(values),
        else: Enum.sort_by(values, fn {value, count} -> {value not in pressed, -count} end)

    if none > 0, do: ordered ++ [{Entries.none(), none}], else: ordered
  end

  defp offered_toggles(surface) do
    for {axis, _heading} <- @grouped,
        {value, _count} <- toggles(axis, surface.facets[axis], surface.query),
        do: {axis, value}
  end

  defp toggle_label(axis, value, labels) do
    cond do
      value == Entries.none() -> Chrome.absent(axis)
      axis == "category" -> Surfaces.category_icon(value).name
      axis in ["person", "place"] -> Map.fetch!(labels, value)
      true -> value
    end
  end

  defp nothing_on("category"), do: "None recorded"
  defp nothing_on("decade"), do: "None recorded"
  defp nothing_on("person"), do: "No one"
  defp nothing_on("place"), do: "None recorded"

  defp toggle_face(true) do
    [
      "min-h-control-height flex items-center gap-2 rounded-sm px-4 text-body-sm",
      "bg-fill-subtle-strong text-on-surface-strong",
      "border-[length:var(--sys-border-width-component)] border-border-strong"
    ]
  end

  defp toggle_face(false), do: [chip(), "text-on-surface-strong"]

  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture"
  attr :device_id, :string, default: nil

  defp results(%{surface: %{query: %{term: nil}}} = assigns) do
    ~H"""
    <header class="mb-6">
      <h1 class="text-title-sm font-semibold text-on-surface-strong">Search</h1>
    </header>
    """
  end

  defp results(assigns) do
    ~H"""
    <header class="mb-6 flex flex-col gap-1">
      <h1
        id="surface-heading"
        tabindex="-1"
        class="text-title-sm font-semibold text-on-surface-strong"
      >
        “<bdi>{@surface.query.term}</bdi>”
      </h1>
      <p id="search-standing" class="text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@surface.total}</span> {searched_of(@surface)}
      </p>
    </header>

    <ol
      :if={@surface.entries != []}
      id="search-results"
      class={[
        "flex flex-col divide-y divide-border-subtle rounded-md bg-surface-raised",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <li :for={{id, at} <- Enum.with_index(@surface.entries, 1)}>
        <.row
          position={position(at, @surface)}
          res={id}
          at={@surface |> opened(id) |> Members.path()}
          plays?={plays?(@surface, id)}
          left_off={@surface.continue && Map.fetch!(@surface.continue, id)}
          device_id={@device_id}
          name={Map.fetch!(@surface.names, id)}
          category={@surface.categories[id]}
          members={@surface.members[id]}
          credited={@surface.credited[id] || []}
          picture={@pictures[id]}
          format={@surface.formats[id]}
          alike={@surface.alike[id]}
          in_sets={Map.get(@surface.in_sets, id, [])}
          matched={
            Search.matched_through(
              Map.get(@surface.matched, id, []),
              on_the_row(@surface, id)
            )
          }
        />
      </li>
    </ol>

    <.further id="search-further" surface={@surface} />

    <p :if={@surface.entries == []} class="text-body-md text-on-surface-muted">
      No name contains “{@surface.query.term}”
    </p>

    <section :if={@surface.entries != []} class="mt-10" aria-labelledby="further-heading">
      <h2 id="further-heading" class="mb-3 text-body-md font-semibold text-on-surface-strong">
        Narrow
      </h2>
      <.kinds
        facet={@surface.facets["category"]}
        query={@surface.query}
        whole={@surface.catalogue}
      />
    </section>
    """
  end

  defp on_the_row(surface, id) do
    [Map.fetch!(surface.names, id)] ++
      (surface.credited[id] || []) ++
      Enum.map(Map.get(surface.in_sets, id, []), & &1.name)
  end

  defp searched_of(surface) do
    "of #{surface.catalogue} #{holdings(surface.catalogue)}#{within(surface.query.mode)} · " <>
      ordered_by(surface.ordering)
  end

  defp within("everything"), do: ""
  defp within(mode), do: " in #{String.downcase(mode_noun(mode))}"

  defp ordered_by(:resolved), do: "by name"
  defp ordered_by(:ordering), do: "by filing name"
  defp ordered_by(:mixed), do: "by filing name, else name"

  defp holdings(1), do: "holding"
  defp holdings(_many), do: "holdings"

  defp showing(surface) do
    case Map.get(surface.query.facets, "category", []) do
      [] ->
        mode_noun(surface.query.mode)

      kinds ->
        [first | rest] = kinds |> Enum.map(&kind_named/1) |> Enum.sort()
        in_words([first | Enum.map(rest, &within_a_phrase/1)])
    end
  end

  defp within_a_phrase(name) do
    {first, rest} = String.split_at(name, 1)
    String.downcase(first) <> rest
  end

  defp made_when(query) do
    {undated, decades} = query |> Query.on("decade") |> Enum.split_with(&(&1 == Entries.none()))
    phrases = [decades_said(decades, undated != []), years_said(Query.on(query, "year"))]

    case Enum.reject(phrases, &is_nil/1) do
      [] -> ""
      said -> " " <> Enum.join(said, ", ")
    end
  end

  defp decades_said([], false), do: nil
  defp decades_said([], true), do: "with no date recorded"

  defp decades_said(decades, undated?) do
    from = "from " <> in_words(Enum.map(decades, &"the #{&1}"))

    if undated?, do: from <> " or undated", else: from
  end

  defp years_said([]), do: nil
  defp years_said(years), do: "in " <> in_words(years)

  defp uncredited_said?(surface), do: surface.uncredited > 0

  defp in_order("recently_added"), do: "most recently arrived first"
  defp in_order("continue"), do: "most recently left off first"
  defp in_order(_by_identifier), do: "in catalogue order"

  defp kind_named(value) do
    if value == Entries.none(),
      do: Chrome.absent("category"),
      else: Surfaces.category_icon(value).name
  end

  defp mode_noun(mode) do
    {_slug, noun, _glyph, _at} = Enum.find(Chrome.modes(), &(elem(&1, 0) == mode))

    noun
  end

  defp in_words([one]), do: one

  defp in_words(several),
    do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)

  @on_a_phone 4

  attr :facet, :any, required: true
  attr :query, Query, required: true

  attr :whole, :integer,
    required: true,
    doc: "what the mode holds unnarrowed"

  attr :every, :boolean,
    default: true,
    doc: "whether every kind is drawn"

  defp kinds(assigns) do
    values = Enum.sort_by(recorded(assigns.facet), &(-elem(&1, 1)))

    assigns =
      assigns
      |> assign(:values, values)
      |> assign(:unkinded, recording_none(assigns.facet))
      |> assign(:on_a_phone, @on_a_phone)

    kind_band(assigns)
  end

  defp kind_band(%{values: []} = assigns) do
    ~H"""
    <section aria-labelledby="kinds-heading">
      <h2 id="kinds-heading" class="mb-3 text-body-md font-semibold text-on-surface-strong">
        By kind
      </h2>
      <p :if={@unkinded == 0} class="text-body-md text-on-surface-muted">
        Nothing held
      </p>
      <p :if={@unkinded > 0} class="text-body-md text-on-surface-muted">
        No kind recorded
      </p>
    </section>
    """
  end

  defp kind_band(assigns) do
    ~H"""
    <section aria-labelledby="kinds-heading">
      <div class="flex flex-wrap items-baseline gap-x-3">
        <h2 id="kinds-heading" class="text-body-md font-semibold text-on-surface-strong">By kind</h2>
        <p class="text-body-sm text-on-surface-muted">Most held first</p>
      </div>
      <ul id="kinds" class="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-4">
        <li
          :for={{{value, count}, at} <- Enum.with_index(@values)}
          class={(!@every and at >= @on_a_phone) && "max-md:hidden"}
        >
          <.kind
            value={value}
            count={count}
            share={share(count, @whole)}
            at={Chrome.address(Query.narrow(@query, "category", value))}
          />
        </li>
      </ul>
      <button
        :if={!@every and length(@values) > @on_a_phone}
        type="button"
        id="every-kind"
        phx-click="every-kind"
        aria-controls="kinds"
        aria-expanded="false"
        class={["md:hidden mt-3 w-full justify-center", chip()]}
      >
        Every kind
      </button>
    </section>
    """
  end

  attr :value, :string, required: true
  attr :count, :integer, required: true
  attr :share, :integer, required: true
  attr :at, :string, required: true

  defp kind(assigns) do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.value))

    ~H"""
    <.link
      id={"kind-#{@value}"}
      patch={@at}
      class={[
        "flex flex-col gap-3 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "hover:border-border-strong"
      ]}
    >
      <span class="flex items-center gap-3">
        <.icon name={@mark.glyph} class={[hue(@mark.class), "shrink-0"]} />
        <span class="min-w-0 grow break-words text-body-md text-on-surface-strong">
          {@mark.name}
        </span>
        <span class="text-title-sm font-semibold tabular-nums text-on-surface-strong">
          {@count}
        </span>
      </span>
      <span class="block h-1 overflow-hidden rounded-full bg-surface-overlay">
        <span class={["block h-full", bar(@mark.class)]} style={"width: #{@share}%"}></span>
      </span>
    </.link>
    """
  end

  defp chip do
    [
      "min-h-control-height flex items-center gap-2 rounded-sm px-4 text-body-sm",
      "bg-fill-subtle hover:bg-fill-subtle-strong",
      "border-[length:var(--sys-border-width-component)]",
      "border-border-component hover:border-border-component-strong"
    ]
  end

  defp share(_count, 0), do: 0
  defp share(count, most), do: round(count / most * 100)

  defp gridded?(%{continue: %{}}), do: false

  defp gridded?(surface) do
    surface.entries != [] and
      Enum.all?(surface.entries, &Surfaces.gridded?(surface.categories[&1]))
  end

  @row 3.6

  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture"
  attr :selected, :list, required: true
  attr :selecting, :boolean, required: true
  attr :standing, :map, required: true

  defp grid(assigns) do
    assigns =
      assign(assigns,
        full: @row,
        at: Map.new(Enum.with_index(assigns.surface.entries, 1))
      )

    ~H"""
    <ul class="flex flex-col gap-3">
      <li :for={{row, filled} <- justified(@surface)} class="flex flex-wrap gap-3">
        <div
          :for={{id, shape} <- row}
          style={"flex: #{shape} 0 0%"}
          class="min-w-40"
        >
          <.tile
            res={id}
            at={Members.path(%{work_id: id, category: @surface.categories[id]})}
            name={Map.fetch!(@surface.names, id)}
            mark={mark(@surface.categories[id])}
            picture={@pictures[id]}
            reserved={shape}
            selecting={@selecting}
            selected={id in @selected}
            standing={Map.get(@standing, id)}
            position={position(@at[id], @surface)}
            absent={absent_on_tile(@surface, id)}
          />
        </div>

        <div :if={filled < @full} aria-hidden="true" style={"flex: #{@full - filled} 0 0%"}></div>
      </li>
    </ul>
    """
  end

  defp absent_on_tile(surface, id) do
    date =
      if surface.dates[id] == nil,
        do: [
          {"Date",
           Atom.to_string(Evidence.state(surface.evidence[id], "time_span", :not_yet_examined))}
        ],
        else: []

    shape =
      if surface.geometry[surface.borne[id]] == nil,
        do: [{"Shape", "not_yet_examined"}],
        else: []

    date ++ shape
  end

  defp justified(surface) do
    surface.entries
    |> Enum.map(fn id -> {id, shape(surface, id)} end)
    |> Enum.chunk_while(
      {[], 0.0},
      fn {_id, shape} = tile, {row, filled} ->
        if filled + shape >= @row,
          do: {:cont, {Enum.reverse([tile | row]), filled + shape}, {[], 0.0}},
          else: {:cont, {[tile | row], filled + shape}}
      end,
      fn
        {[], _none} -> {:cont, {[], 0.0}}
        {row, filled} -> {:cont, {Enum.reverse(row), filled}, {[], 0.0}}
      end
    )
  end

  defp shape(surface, id), do: reserved(surface, id) || 1.0

  defp reserved(surface, id) do
    Geometry.reserve(surface.geometry[surface.borne[id]], surface.categories[id])
  end

  attr :res, :string, required: true
  attr :at, :string, required: true
  attr :name, :string, required: true
  attr :mark, :any, required: true
  attr :picture, :map, default: nil, doc: "its picture"
  attr :reserved, :any, default: nil
  attr :selecting, :boolean, required: true
  attr :selected, :boolean, required: true
  attr :standing, :any, default: nil, doc: "what is known of its bytes"
  attr :position, :string, required: true, doc: "where it is in the window, and of how many"
  attr :absent, :list, default: [], doc: "what it does not hold, each with its state"

  defp tile(assigns) do
    ~H"""
    <div class="relative flex flex-col gap-2">
      <label
        :if={@selecting}
        for={"select-#{@res}"}
        class="absolute start-0 top-0 z-10 flex size-12 cursor-pointer items-center justify-center"
      >
        <span class="flex size-8 items-center justify-center rounded-sm bg-surface-base">
          <input
            type="checkbox"
            id={"select-#{@res}"}
            phx-click="select"
            phx-value-res={@res}
            checked={@selected}
            class="size-6 accent-[color:var(--sys-color-border-strong)]"
          />
        </span>
        <span class="sr-only">Select <bdi>{@name}</bdi></span>
      </label>

      <.link
        id={"tile-#{@res}"}
        navigate={@at}
        aria-describedby={"position-of-#{@res}"}
        class="group flex flex-col gap-2"
      >
        <span
          class={[
            "flex items-center justify-center overflow-hidden rounded-md",
            "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
            "bg-surface-raised group-hover:border-border-strong",
            @selected &&
              "outline-[length:var(--sys-border-width-component)] outline-offset-2 outline-border-strong"
          ]}
          style={@reserved && "aspect-ratio: #{@reserved}"}
        >
          <Picture.picture id={"picture-#{@res}"} picture={@picture}>
            <.icon name={glyph(@mark)} class={ink(@mark)} />
          </Picture.picture>
        </span>

        <span class="flex items-center gap-2">
          <.icon name={glyph(@mark)} class={["shrink-0", ink(@mark)]} />
          <span dir="auto" class="truncate text-body-sm text-on-surface-strong">{@name}</span>
        </span>
      </.link>

      <span id={"position-of-#{@res}"} class="sr-only">{@position}</span>

      <ul :if={@absent != []} id={"absent-on-#{@res}"} class="flex flex-col gap-0.5">
        <li :for={{label, state} <- @absent} class="text-caption text-on-surface-muted">
          {label}: <Absence.statement state={state} />
        </li>
      </ul>

      <div :if={@standing} class="flex">
        <Standing.badge id={"standing-#{@res}"} standing={@standing} />
      </div>
    </div>
    """
  end

  attr :res, :string, required: true
  attr :at, :string, required: true
  attr :name, :string, required: true
  attr :category, :string, default: nil
  attr :plays?, :boolean, required: true

  attr :left_off, :map,
    default: nil,
    doc: "what the row goes back to, in Continue"

  attr :device_id, :string, default: nil, doc: "the device this page is open on"
  attr :members, :integer, default: nil
  attr :credited, :list, default: []
  attr :picture, :map, default: nil, doc: "its cover"
  attr :format, :string, default: nil
  attr :in_sets, :list, default: [], doc: "the household's sets it is kept in, and where"

  attr :alike, :string,
    default: nil,
    doc: "disambiguator, where another result shares the name"

  attr :matched, :string,
    default: nil,
    doc: "matched name, where a search reached this through a name not shown"

  attr :selectable, :boolean, default: false
  attr :selected, :boolean, default: false
  attr :standing, :any, default: nil, doc: "what is known of its bytes, where it is selectable"
  attr :position, :string, required: true, doc: "where it is in the window, and of how many"

  defp row(assigns) do
    assigns = assign(assigns, :mark, mark(assigns.category))

    ~H"""
    <div class={[
      "flex items-center gap-2 pe-2",
      @selected &&
        "bg-fill-subtle border-s-[length:var(--sys-border-width-component)] border-s-border-strong",
      !@selected && @selectable && "ps-[var(--sys-border-width-component)] hover:bg-fill-subtle",
      !@selectable && "hover:bg-fill-subtle"
    ]}>
      <label
        :if={@selectable}
        for={"select-#{@res}"}
        class="flex size-12 shrink-0 cursor-pointer items-center justify-center"
      >
        <input
          type="checkbox"
          id={"select-#{@res}"}
          phx-click="select"
          phx-value-res={@res}
          checked={@selected}
          class="size-6 accent-[color:var(--sys-color-border-strong)]"
        />
        <span class="sr-only">Select <bdi>{@name}</bdi></span>
      </label>

      <.link
        id={"row-#{@res}"}
        navigate={@at}
        aria-describedby={"position-of-#{@res}"}
        class="flex min-w-0 grow items-center gap-4 px-2 py-3"
      >
        <.cover res={@res} picture={@picture} mark={@mark} />
        <span class="flex min-w-0 grow flex-col gap-0.5">
          <span class="break-words text-body-md text-on-surface-strong">
            <bdi>{@name}</bdi><span :if={@alike} class="font-normal text-on-surface-muted"> (<bdi>{@alike}</bdi>)</span>
          </span>
          <span class="truncate text-body-sm text-on-surface-muted">
            {said(@in_sets, @credited, @mark, @members, @format)}
          </span>
          <LeftOff.lines
            :if={@left_off}
            id={"left-off-#{@res}"}
            entry={@left_off}
            holding={@category}
            device_id={@device_id}
          />
          <span :if={@matched} class="truncate text-body-sm text-on-surface-muted">
            Matched “<bdi>{@matched}</bdi>”
          </span>
        </span>
      </.link>

      <span id={"position-of-#{@res}"} class="sr-only">{@position}</span>

      <Standing.badge :if={@standing} id={"standing-#{@res}"} standing={@standing} />

      <button
        :if={@plays?}
        type="button"
        id={"play-#{@res}"}
        phx-click="play"
        phx-value-res={@res}
        aria-label={"Play #{Words.isolated(@name)}"}
        class={[
          "min-h-control-height min-w-control-height flex shrink-0 items-center justify-center",
          "rounded-md text-on-surface-strong hover:bg-fill-subtle-strong"
        ]}
      >
        <.icon name="hero-play-mini" />
      </button>

      <button
        :if={@left_off}
        type="button"
        id={"dismiss-#{@res}"}
        phx-click="dismiss"
        phx-value-res={@res}
        aria-label={"Dismiss #{Words.isolated(@name)}"}
        class={[
          "min-h-control-height min-w-control-height flex shrink-0 items-center justify-center",
          "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong"
        ]}
      >
        <.icon name="hero-x-mark-mini" />
      </button>
    </div>
    """
  end

  defp plays?(surface, id) do
    %{category: category} = opened(surface, id)
    category != nil and Surfaces.plays?(category)
  end

  defp position(at, surface), do: "#{at} of #{length(surface.entries)}"

  attr :id, :string, required: true
  attr :surface, :map, required: true

  defp further(assigns) do
    shown = length(assigns.surface.entries)

    assigns =
      assign(assigns, shown: shown, step: min(Browse.window(), assigns.surface.total - shown))

    ~H"""
    <div :if={@step > 0} id={@id} class="mt-4 flex flex-wrap items-center gap-x-4 gap-y-2">
      <p id={"#{@id}-said"} class="text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@shown}</span>
        of {@surface.total} {holdings(@surface.total)} shown
      </p>
      <.button
        id={"#{@id}-next"}
        patch={shown_further(@surface.query, @shown + @step)}
        aria-describedby={"#{@id}-said"}
      >
        Next {@step}
      </.button>
    </div>
    """
  end

  defp shown_further(query, shown) do
    query
    |> Chrome.address()
    |> URI.parse()
    |> URI.append_query(URI.encode_query(%{"shown" => shown}))
    |> URI.to_string()
  end

  defp mark(nil), do: :unkinded
  defp mark(category), do: Surfaces.category_icon(category)

  defp glyph(:unkinded), do: "state-not-yet-examined"
  defp glyph(mark), do: mark.glyph

  defp ink(:unkinded), do: "text-on-surface-muted"
  defp ink(mark), do: hue(mark.class)

  defp kind(:unkinded, _members), do: Chrome.absent("category")
  defp kind(mark, members), do: "#{mark.one}#{gathered(mark, members)}"

  defp said(in_sets, credited, mark, members, format) do
    (Enum.map(in_sets, &"#{&1.position} of #{&1.of} in #{Words.isolated(&1.name)}") ++
       [said(credited, mark, members), format])
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp said([], mark, members), do: kind(mark, members)

  defp said(credited, mark, members),
    do: "#{Enum.map_join(credited, ", ", &Words.isolated/1)} · #{kind(mark, members)}"

  attr :res, :string, required: true
  attr :picture, :map, default: nil
  attr :mark, :any, required: true

  defp cover(assigns) do
    ~H"""
    <span class={[
      "flex size-11 shrink-0 items-center justify-center overflow-hidden rounded-md",
      "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
      "bg-surface-raised"
    ]}>
      <Picture.picture id={"cover-#{@res}"} picture={@picture}>
        <.icon name={glyph(@mark)} class={ink(@mark)} />
      </Picture.picture>
    </span>
    """
  end

  defp gathered(%{members: nil}, _count), do: ""
  defp gathered(_mark, nil), do: ""
  defp gathered(%{members: noun}, 1), do: " · 1 #{String.trim_trailing(noun, "s")}"
  defp gathered(%{members: noun}, count), do: " · #{count} #{noun}"

  defp hue(class), do: Picture.hue(class)

  defp bar("video"), do: "bg-class-video forced-color-adjust-none"
  defp bar("audio"), do: "bg-class-audio forced-color-adjust-none"
  defp bar("image"), do: "bg-class-image forced-color-adjust-none"
  defp bar("text"), do: "bg-class-text forced-color-adjust-none"
  defp bar("software"), do: "bg-class-software forced-color-adjust-none"
  defp bar("package"), do: "bg-class-package forced-color-adjust-none"

  @named 4

  attr :facet, :any, required: true
  attr :labels, :map, required: true
  attr :places, :any, required: true
  attr :total, :integer, required: true

  defp people(assigns) do
    values = offered(assigns.facet)

    assigns =
      assigns
      |> assign(:values, Enum.take(values, @named))
      |> assign(:rest, max(length(values) - @named, 0))
      |> assign(:places_offered, offered(assigns.places))
      |> assign(:unplaced, recording_none(assigns.places))

    ~H"""
    <section aria-labelledby="people-heading">
      <h2 id="people-heading" class="text-body-md font-semibold text-on-surface-strong">
        By person and place
      </h2>
      <ul :if={@values != [] or @places_offered != []} class="mt-3 flex flex-wrap gap-2">
        <li :for={{value, count} <- @values}>
          <.link id={"people-band-#{value}"} patch={~p"/everything?#{[person: value]}"} class={chip()}>
            <.icon name="hero-user-mini" class="text-on-surface-muted" />
            <span dir="auto" class="text-on-surface-strong">{Map.fetch!(@labels, value)}</span>
            <span class="font-mono text-caption text-on-surface-muted">{count}</span>
          </.link>
        </li>

        <li :if={@rest > 0}>
          <.link id="people-band-more" navigate={~p"/people"} class={chip()}>
            <span class="text-on-surface-muted">{@rest} more</span>
          </.link>
        </li>

        <li :for={{value, count} <- @places_offered}>
          <.link id={"places-band-#{value}"} patch={~p"/everything?#{[place: value]}"} class={chip()}>
            <.icon name="hero-map-pin-mini" class="text-on-surface-muted" />
            <span dir="auto" class="text-on-surface-strong">{Map.fetch!(@labels, value)}</span>
            <span class="font-mono text-caption text-on-surface-muted">{count}</span>
          </.link>
        </li>

        <li :if={@places_offered != [] and @unplaced > 0}>
          <.link
            id="places-band-none"
            patch={~p"/everything?#{[place: Entries.none()]}"}
            class={chip()}
          >
            <span class="text-on-surface-muted">{Chrome.absent("place")}</span>
            <span class="font-mono text-caption text-on-surface-muted">{@unplaced}</span>
          </.link>
        </li>
      </ul>

      <p :if={@values == []} class="mt-3 text-body-md text-on-surface-muted">
        No one credited
      </p>

      <p :if={@places_offered == [] and @total > 0} class="mt-3 text-body-sm text-on-surface-muted">
        No place recorded
      </p>
    </section>
    """
  end

  defp offered(facet), do: facet |> recorded() |> Enum.sort_by(&(-elem(&1, 1)))

  attr :doors, :list, required: true

  defp unfinished(assigns) do
    ~H"""
    <section aria-labelledby="unfinished-heading">
      <h2 id="unfinished-heading" class="mb-3 text-body-md font-semibold text-on-surface-strong">
        Unfinished
      </h2>
      <ul class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <li :for={door <- @doors}>
          <.door
            at={door_at(door.bucket)}
            label={door_label(door.bucket)}
            count={door.count}
            open={door.any?}
            glyph={glyph_of(door.bucket)}
            why={door_shut(door.bucket)}
          />
        </li>
      </ul>
    </section>
    """
  end

  defp door_label("not_looked_at"), do: "Not looked at"
  defp door_label("unverified"), do: "Unverified"
  defp door_label("no_date_recorded"), do: "No date recorded"
  defp door_label("no_kind_recorded"), do: "No kind recorded"
  defp door_label("needs_a_decision"), do: "Needs a decision"

  defp door_at("unverified"), do: ~p"/findings"
  defp door_at("needs_a_decision"), do: ~p"/findings"
  defp door_at("no_date_recorded"), do: ~p"/everything?#{[decade: Entries.none()]}"
  defp door_at("no_kind_recorded"), do: ~p"/everything?#{[category: Entries.none()]}"
  defp door_at("not_looked_at"), do: ~p"/everything?#{[looked: "no"]}"

  defp glyph_of("unverified"), do: {"integrity-overdue-mini", "text-status-warning"}
  defp glyph_of("needs_a_decision"), do: {"hero-exclamation-triangle-mini", "text-status-error"}
  defp glyph_of("no_date_recorded"), do: {"hero-clock-mini", "text-on-surface-muted"}
  defp glyph_of("no_kind_recorded"), do: {"state-not-yet-examined-mini", "text-on-surface-muted"}
  defp glyph_of("not_looked_at"), do: nil

  defp door_shut("not_looked_at"), do: "Everything looked at"
  defp door_shut("unverified"), do: nil
  defp door_shut("no_date_recorded"), do: nil
  defp door_shut("no_kind_recorded"), do: nil
  defp door_shut("needs_a_decision"), do: nil

  attr :facets, :map, required: true
  attr :heading, :string, required: true, values: ~w(h2 h3)

  defp inert_axes(assigns) do
    ~H"""
    <section
      :for={{axis, {:inert, why}} <- elsewhere(@facets)}
      id={"inert-#{axis}"}
      aria-labelledby={"inert-#{axis}-heading"}
    >
      <h2
        :if={@heading == "h2"}
        id={"inert-#{axis}-heading"}
        class="text-body-md font-semibold text-on-surface-strong"
      >
        {axis_noun(axis)}
      </h2>
      <h3
        :if={@heading == "h3"}
        id={"inert-#{axis}-heading"}
        class="text-body-md font-semibold text-on-surface-strong"
      >
        {axis_noun(axis)}
      </h3>
      <p class="mt-2 text-body-sm text-on-surface-muted">{why}</p>
    </section>
    """
  end

  defp elsewhere(facets), do: Enum.sort(facets)

  defp axis_noun("person"), do: "People"
  defp axis_noun("place"), do: "Places"
  defp axis_noun("decade"), do: "Decades"
  defp axis_noun("language"), do: "Languages"

  attr :at, :string, required: true
  attr :label, :string, required: true
  attr :count, :any, default: nil
  attr :open, :boolean, default: true
  attr :glyph, :any, default: nil, doc: "the glyph and its ink, where the door has one"
  attr :why, :string, default: nil, doc: "what a shut door without a count stands for"

  defp door(%{open: false} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"door-#{slug(@label)}"}
      aria-describedby={@why && "door-#{slug(@label)}-why"}
      class={[door_face(), "w-full text-start disabled:opacity-100"]}
    >
      <.door_glyph glyph={@glyph} />
      <span class="grow text-on-surface-muted">{@label}</span>
      <span :if={@count} class="font-mono text-caption text-on-surface-muted">{@count}</span>
    </button>
    <p :if={@why} id={"door-#{slug(@label)}-why"} class="sr-only">{@why}</p>
    """
  end

  defp door(assigns) do
    ~H"""
    <.link id={"door-#{slug(@label)}"} navigate={@at} class={door_face()}>
      <.door_glyph glyph={@glyph} />
      <span class="grow text-on-surface-strong">{@label}</span>
      <span :if={@count} class="font-mono text-caption text-on-surface-strong">{@count}</span>
    </.link>
    """
  end

  attr :glyph, :any, required: true

  defp door_glyph(%{glyph: nil} = assigns), do: ~H""

  defp door_glyph(assigns) do
    assigns = assign(assigns, name: elem(assigns.glyph, 0), ink: elem(assigns.glyph, 1))

    ~H"""
    <.icon name={@name} class={["shrink-0", @ink]} />
    """
  end

  defp door_face do
    [
      "min-h-control-height flex items-center gap-3 rounded-md bg-surface-raised px-4 text-body-sm",
      "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
      "hover:border-border-strong"
    ]
  end

  defp slug(label), do: label |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")
end
