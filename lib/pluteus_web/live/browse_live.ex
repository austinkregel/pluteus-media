defmodule PluteusWeb.BrowseLive do
  @moduledoc """
  A browse mode's surface.

  One LiveView for every mode. Every mode resolves to one faceted surface, and the modes
  differ in what they select rather than in what they are, so the mode arrives as the
  route's `live_action` and a mode gaining a surface is a route and a selection rather
  than another page.

  ## One surface, two phases

  With nothing narrowed the facet values *are* the content: the kinds, the doors into
  unfinished work, and the axes that answer nothing, named and inert. Narrow it and the
  values recede, the rows take over, and each choice becomes a chip in the rail. That is
  one surface in two phases rather than a dashboard and a results page.

  Each phase states the basis it orders on, because nothing here ranks: the doors go by
  what is behind them, and the rows by when the catalog took each holding.
  """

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

    # A check of a holding's bytes finishing changes what its row says, and a picture
    # being made, or failing to be, changes what its tile or row shows, so the surface
    # hears of each.
    if connected?(socket) do
      :ok = Assets.subscribe_checked()
      :ok = Presentation.subscribe()
    end

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:announcement, "")
     |> assign(:device_id, session["device_id"])
     |> assign(:transport, Interface.transport(session))
     |> assign(selected: [], standing: %{}, shown_assets: MapSet.new(), acted: nil, undo: nil)
     |> assign(:pictures, %{})
     |> assign(:changed, [])
     |> assign(:every_kind, false)}
  end

  # The query is read from the parameters on every navigation rather than held. The
  # narrowing is part of the address: a surface that kept it in the socket could not be
  # linked to, reloaded or gone back to.
  #
  # A selection is of the rows shown, so what is no longer shown leaves it. How many are
  # shown is the address's too, so a widened list survives a reload and a step back; a
  # narrowing changes what is listed, and its address starts the window again.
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
       |> assign(:changed, changed(surface, socket.assigns))}
    else
      {:error, refusal} ->
        {:noreply,
         socket
         |> put_flash(:error, refused(refusal))
         |> assign(surface: nil, pictures: %{})}
    end
  end

  # How many entries the address asks for. Unstated, it is the first window; stated, it is
  # a count, and anything else is a malformed address rather than a count to guess at.
  defp window(nil), do: {:ok, Browse.window()}

  defp window(stated) do
    if stated =~ ~r/\A[1-9][0-9]*\z/,
      do: {:ok, String.to_integer(stated)},
      else: {:error, {:not_a_window, stated}}
  end

  # The same list shown further moves focus to the first entry the step brought, since
  # reaching those is what the step was pressed for and the control that was pressed is
  # left behind them (spec-10 §17.5 moves focus only on a person's own action, and this is
  # one). Any other navigation leaves focus to the Focus hook.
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

  # The link an entry is reached by: a tile's on a grid of pictures, a row's everywhere else.
  defp entry_link(:search, _surface, id), do: "row-#{id}"

  defp entry_link(_mode, surface, id),
    do: if(gridded?(surface), do: "tile-#{id}", else: "row-#{id}")

  # Where the places the Places index lists are, which only that index draws: reading the
  # gazetteer for a surface that shows no map would be a query asked for nothing.
  defp mapped(surface) do
    if places?(surface),
      do: surface.facets["place"] |> offered() |> Enum.map(&elem(&1, 0)) |> Places.mapped(),
      else: nil
  end

  # What each row says of its bytes, for the rows a selection is made from.
  defp rows_standing(surface) do
    if selectable?(surface), do: Bulk.standing(surface.entries), else: %{}
  end

  # The files those rows are held in, whose checks finishing are the ones that matter here.
  defp shown_assets(surface) do
    if selectable?(surface),
      do: surface.entries |> Bulk.assets() |> Map.values() |> List.flatten() |> MapSet.new(),
      else: MapSet.new()
  end

  # §15.2's field tier is applied to several at once from what a narrowed list shows, the
  # rows of a list or the tiles of a grid of pictures alike.
  defp selectable?(surface), do: listed?(surface)

  # The changes made to several at once from this surface and not undone, the newest few,
  # each with who made it: the viewer's own are said as theirs.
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

  defp made_by(viewer, viewer, _profile), do: "you"

  defp made_by(principal, _viewer, profile) do
    case Interface.principal_name(principal, profile) do
      nil -> "a principal with no person of its own"
      name -> Words.isolated(name)
    end
  end

  # The picture each entry shows: on a grid the holding itself, since there it is the
  # picture (§12.1), and in a list the cover held beside it (§12.2). A surface drawing
  # neither shows none.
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

  # Every check finishing is announced to every surface, and only one of these rows' own
  # changes what they say.
  @impl Phoenix.LiveView
  def handle_info({:checked, asset}, socket) do
    if MapSet.member?(socket.assigns.shown_assets, asset),
      do: {:noreply, assign(socket, :standing, rows_standing(socket.assigns.surface))},
      else: {:noreply, socket}
  end

  # As with checks: every picture's attempt ending is announced, and only one of these
  # entries' own changes what is drawn.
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

  # The pair is decided where pairs are, so the person is taken to its card with its levels
  # open.
  def handle_info({:selection, {:proposed, pair}}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/findings?pair=#{pair}")}

  # Search reads a term and the mode it searches within; a mode reads its own name from
  # the route and never a term, so an address cannot make a browse surface a results page.
  defp parsed(:search, params), do: Query.parse_search(params)
  defp parsed(mode, params), do: Query.parse(Atom.to_string(mode), params)

  # A film is watched, and the bar beneath this page has no picture to show it on, so
  # pressing play on one opens the surface that has and starts it there. Anything else plays
  # in the bar, which is a LiveView of its own: a surface starts something and says so on
  # the principal's own topic rather than rendering the result itself.
  @impl Phoenix.LiveView
  def handle_event("play", %{"res" => id}, socket) do
    %{work_id: work_id, category: category} = opened(socket.assigns.surface, id)

    if Surfaces.watched?(category),
      do: {:noreply, push_navigate(socket, to: ~p"/works/#{work_id}/play?playing=true")},
      else: {:noreply, sounded(socket, work_id)}
  end

  # A dismissal is silent (§13.4). Focus moves to the row that takes the dismissed one's
  # place, or the one before it at the end, or the heading where none is left.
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

  # A facet value is a toggle: pressing it adds it to the query, and pressing it again takes
  # it off, leaving the rest. Only a value the surface offered may be pressed.
  #
  # The value travels as `choice`: a button's own `value` attribute is sent under `value`
  # and would stand in place of the facet's.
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

  # The rail's chips: each takes its own value off and leaves the rest, and the term's
  # leaves the facets on. A narrowing is a narrowing of a mode or of a search, and removing
  # one leaves neither. Only a chip the rail drew may be removed.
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

  # A row is selected or not by its own box, and only a row shown may be.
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

  # The notice beside a maker named or a date set offers to put back what each said
  # before, for as long as the notice stands, and the changes made here before it are
  # offered beneath the heading after it has gone.
  def handle_event("undo-selection", _params, %{assigns: %{undo: nil}}),
    do: raise(ArgumentError, "nothing done here is offered to be undone")

  def handle_event("undo-selection", _params, socket),
    do: {:noreply, undone(socket, socket.assigns.undo)}

  def handle_event("undo-change", %{"change" => id}, socket) do
    unless Enum.any?(socket.assigns.changed, &(&1.id == id and &1.standing == :undoable)),
      do: raise(ArgumentError, "#{id} is not a change this surface offers to undo")

    {:noreply, undone(socket, id)}
  end

  # What a row opens and plays: the entry itself, or in Continue what the entry goes back
  # to, which for a series is the episode.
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

      # No row offers this, so reaching it means a press arrived for a holding the
      # surface does not present a play control for.
      {:error, {:not_played, category}} ->
        put_flash(socket, :error, not_played(category))
    end
  end

  # Another member may have changed one of them, or undone it, while this page was open,
  # and either is said in place of what was put back.
  defp undone(socket, change) do
    said =
      case Bulk.undo(socket.assigns.principal_id, change) do
        {:ok, works} ->
          "Put back what was said of #{Words.number(length(works))} before."

        {:error, {:changed_since, work}} ->
          "#{Words.isolated(name_of(socket.assigns, work))} was changed since, so nothing was put back."

        {:error, {:gone, _work}} ->
          "One of them has since been removed or made one with another, so nothing was " <>
            "put back."

        {:error, :undone} ->
          "Someone undid this while the page was open."
      end

    socket |> drawn_again() |> assign(acted: {:done, said}, announcement: said, undo: nil)
  end

  # The surface read again after something here changed what it shows, with the pictures of
  # what it now shows, and the selection kept to what it still shows.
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

  # A holding the surface may no longer show, by the name it is known by.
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

  # A check begun is marked as each row being checked is, so the notice and the rows it
  # speaks of read as one thing under way; anything else done is a notice of it.
  defp acted_glyph({:checking, _said}), do: "hero-arrow-path-mini"
  defp acted_glyph({:done, _said}), do: "hero-information-circle-mini"

  # A change kept from before, said as what was done to how many.
  defp change_said(%{said: %{field: :issued, value: date}, works: works}),
    do: "Set the date #{Words.date(date)} on #{Words.number(length(works))}"

  defp change_said(%{said: %{value: name}, works: works}),
    do: "Named #{Words.isolated(name)} on #{Words.number(length(works))}"

  defp change_day(%{made_at: at}), do: Calendar.strftime(at, "%-d %B %Y")

  defp change_stopped({:changed_since, work}, surface, profile),
    do:
      "#{Words.isolated(name_of(%{surface: surface, profile: profile}, work))} was changed " <>
        "since, so this can no longer be undone."

  defp change_stopped({:gone, _work}, _surface, _profile),
    do:
      "One of them has since been removed or made one with another, so this can no longer be undone."

  defp unenrolled do
    "This browser holds no enrolment, so there is nowhere to record what it plays."
  end

  defp not_played(category) do
    "A #{Surfaces.category_icon(category).one |> String.downcase()} is not something " <>
      "that plays, so there is nowhere to start it."
  end

  # What is wrong is named rather than answered with an unnarrowed surface, which would
  # state a narrowing that did not happen.
  defp refused({:unknown_category, value}),
    do: "There is nothing here of a kind called #{value}."

  defp refused({:not_a_year, value}),
    do: "#{value} is not a year."

  defp refused({:not_a_day, value}),
    do: "#{value} is not a day."

  defp refused({:unknown_mode, mode}),
    do: "There is no way of looking at the catalogue called #{mode}."

  defp refused({:inert_axis, axis}),
    do: "This cannot be gone through by #{axis}."

  defp refused({:not_looked, value}),
    do: "#{value} is not something this can say about what you have looked at."

  defp refused({:no_absence, "person"}),
    do: "There is no narrowing to the holdings with nobody credited."

  defp refused({:not_a_window, value}),
    do: "#{value} is not a number of holdings to show."

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      principal_name={@principal_name}
      contexts={@contexts}
      findings={@findings}
      mode={mode_of(@live_action, @surface)}
      announcement={@announcement}
      query={@surface && @surface.query}
      labels={if @surface, do: @surface.labels, else: %{}}
      socket={@socket}
      transport={@transport}
    >
      <div :if={@live_action == :search} id="search" class="mx-auto w-full px-4 py-10 sm:px-6">
        <Layouts.flash_group flash={@flash} />
        <.results
          :if={@surface}
          surface={@surface}
          pictures={@pictures}
          device_id={@device_id}
        />
      </div>

      <div :if={@live_action != :search} id="browse" class="mx-auto w-full px-4 py-10 sm:px-6">
        <Layouts.flash_group flash={@flash} />

        <.doors :if={@surface && gateway?(@surface)} surface={@surface} every_kind={@every_kind} />
        <.spine :if={@surface && spine?(@surface)} surface={@surface} />
        <.agents :if={@surface && agents?(@surface)} surface={@surface} />
        <.atlas :if={@surface && places?(@surface)} surface={@surface} mapped={@mapped} />
        <.rows
          :if={@surface && listed?(@surface)}
          surface={@surface}
          pictures={@pictures}
          selected={@selected}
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

  # A search is within a mode's selection, so the rail goes on marking that mode current.
  defp mode_of(:search, %{query: query}), do: query.mode
  defp mode_of(:search, nil), do: "everything"
  defp mode_of(mode, _surface), do: Atom.to_string(mode)

  # Three ways a mode opens, and a mode opens exactly one of them.
  #
  # The doors are the gateway's own: Everything is the whole catalogue, too much to list,
  # so it opens on the ways in. Time is a spine over when things were made, which §9.2
  # makes the mode rather than a band inside one. Every other mode opens on its selection,
  # and so does any mode that is narrowed.
  defp gateway?(surface), do: surface.query.mode == "everything" and not narrowed?(surface)
  defp spine?(surface), do: surface.query.mode == "time" and not narrowed?(surface)
  defp agents?(surface), do: surface.query.mode == "people" and not narrowed?(surface)
  defp places?(surface), do: surface.query.mode == "places" and not narrowed?(surface)

  defp listed?(surface) do
    not gateway?(surface) and not spine?(surface) and not agents?(surface) and
      not places?(surface)
  end

  defp narrowed?(surface), do: Query.narrowed?(surface.query)

  # The unnarrowed phase: the facet values are the content, and every tile is a door.
  attr :surface, :map, required: true
  attr :every_kind, :boolean, required: true

  defp doors(assigns) do
    ~H"""
    <header class="mb-8">
      <h1 class="text-title-lg font-medium text-on-surface-strong">Everything</h1>
      <p class="mt-1 text-body-sm text-on-surface-muted">
        {Enum.join(standing(@surface), " · ")}
      </p>
    </header>

    <div class="flex flex-col gap-10">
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
      <.inert_axes facets={@surface.facets} />
    </div>
    """
  end

  # An axis's values split from what it holds for the works recording nothing on it: the
  # values are what a band draws, and the absence is said beside them in words.
  defp recorded({:available, values}), do: Enum.reject(values, &(elem(&1, 0) == Entries.none()))
  defp recorded({:inert, _why}), do: []

  defp recording_none({:available, values}) do
    Enum.find_value(values, 0, fn {value, count} -> value == Entries.none() && count end)
  end

  defp recording_none({:inert, _why}), do: 0

  # What the catalogue stands at: how much is held, how much room it takes, and how far
  # back it goes. An empty catalogue has no size worth stating and was never acquired,
  # so those are left out rather than reported as nought and never.
  defp standing(surface) do
    ["#{surface.total} #{holdings(surface.total)}"] ++
      extent_said(surface.bytes) ++ acquired_said(surface.first_acquired)
  end

  defp extent_said(0), do: []
  defp extent_said(bytes), do: [room(bytes)]

  defp acquired_said(nil), do: []

  defp acquired_said(at),
    do: ["first acquired #{Calendar.strftime(at, "%-d %B %Y")}"]

  # Decimal rather than binary multiples, which is what a disk is sold and reported in.
  @units ~w(bytes kB MB GB TB)

  defp room(bytes), do: room(bytes / 1, @units)

  defp room(size, [unit]), do: "#{Float.round(size, 1)} #{unit}"
  defp room(size, [unit | _larger]) when size < 1000, do: "#{Float.round(size, 1)} #{unit}"
  defp room(size, [_unit | larger]), do: room(size / 1000, larger)

  # §9.2's Time: the spine is the mode rather than a band inside another one, so a decade
  # leads further into Time rather than out of it.
  attr :surface, :map, required: true

  defp spine(assigns) do
    ~H"""
    <header class="mb-8">
      <h1 class="text-title-lg font-medium text-on-surface-strong">{showing(@surface)}</h1>
      <p class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@surface.total}</span>
        of {@surface.catalogue} {holdings(@surface.catalogue)}
      </p>
    </header>

    <.decades facet={@surface.facets["decade"]} at={~p"/time"} />
    """
  end

  # §9.2's People: the agents a household's holdings credit, each leading to its own
  # page rather than to the holdings narrowed by it — a person is a res, and the page
  # that is about them is theirs.
  attr :surface, :map, required: true

  defp agents(assigns) do
    assigns = assign(assigns, :values, offered(assigns.surface.facets["person"]))

    ~H"""
    <header class="mb-8">
      <h1 class="text-title-lg font-medium text-on-surface-strong">{showing(@surface)}</h1>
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
          class="flex min-h-target-touch items-center gap-3 py-3 hover:bg-fill-subtle-strong"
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
      Nothing held credits anybody.
    </p>

    <p :if={@surface.uncredited > 0} class="mt-6 text-body-sm text-on-surface-muted">
      {@surface.uncredited} {holdings(@surface.uncredited)} with nobody credited.
    </p>
    """
  end

  defp agents_said(1), do: "person"
  defp agents_said(_many), do: "people"

  # §9.2's Places, "as a list and as a map". The list is every place a holding was made
  # in or within, each leading to the holdings made there; the map draws the places of
  # capture over the land, in a frame that holds them all. Places containing others are
  # listed and not drawn, because a country's gazetteer point is the middle of it and
  # would stand for everything inside.
  #
  # The map is one image named for what it shows. The list holds the links.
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
      <h1 class="text-title-lg font-medium text-on-surface-strong">{showing(@surface)}</h1>
      <p id="places-said" class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{length(@values)}</span>
        {places_said(length(@values))}, where {@made} of {@surface.catalogue}
        {holdings(@surface.catalogue)} {were(@made)} made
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
          class="flex min-h-target-touch items-center gap-3 py-3 hover:bg-fill-subtle-strong"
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
      No place is recorded for anything held.
    </p>

    <p :if={@unplaced > 0} class="mt-6 text-body-sm text-on-surface-muted">
      <.link
        id="places-none"
        patch={~p"/places?#{%{place: Entries.none()}}"}
        class="underline decoration-border-strong underline-offset-4"
      >
        {@unplaced} {holdings(@unplaced)}
      </.link>
      {have(@unplaced)} no place recorded.
    </p>
    """
  end

  defp places_said(1), do: "place"
  defp places_said(_many), do: "places"

  defp drawn_said(%{placed: [_one], unplaced: []}), do: "Where the one place of capture is."

  defp drawn_said(%{placed: placed, unplaced: []}),
    do: "Where the #{Words.number(length(placed))} places of capture are."

  defp drawn_said(%{placed: placed, unplaced: unplaced}) do
    "Where #{Words.number(length(placed))} of the " <>
      "#{Words.number(length(placed) + length(unplaced))} " <>
      "places of capture #{are(length(placed))}. " <>
      "#{Words.capitalized(Words.number(length(unplaced)))} #{are(length(unplaced))} " <>
      "not drawn: nothing held here says where."
  end

  defp are(1), do: "is"
  defp are(_many), do: "are"

  defp have(1), do: "has"
  defp have(_many), do: "have"

  defp were(1), do: "was"
  defp were(_many), do: "were"

  # The frame the map is drawn in, in degrees: the places with room around them, at the
  # map's own two-to-one, and never less than a region's width, so one place is seen
  # with the land around it rather than as a dot filling the frame. Kept within the world.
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

  # A marker as large on the page whatever the frame: a fixed share of its width.
  defp marker(frame) do
    [_x, _y, width, _height] = frame |> String.split(" ") |> Enum.map(&String.to_float/1)

    Float.round(width / 120, 3)
  end

  # spec-01 §3.1's three agent kinds are three addresses, and which one an agent has is
  # the catalogue's answer rather than this surface's to assume.
  defp at(kind, id), do: "/#{Map.fetch!(Native.paths(), kind)}/#{id}"

  # Oldest first. The undated are the axis's own absence, counted and opened like any
  # decade, and set apart at the end because they are not a place on the spine.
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
      <h2 id="decades-heading" class="text-title-md font-medium text-on-surface-strong">
        By when it was made
      </h2>
      <p class="mt-3 text-body-md text-on-surface-muted">
        Nothing here states when it was made.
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
      <h2 id="decades-heading" class="text-title-md font-medium text-on-surface-strong">
        By when it was made
      </h2>
      <%!-- Each decade keeps the width its label needs, and a band of more than the width
            holds scrolls along itself rather than cutting every label to a letter. --%>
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

  # A bar stands for its count against the fullest decade, with a floor so that a decade
  # holding one thing is still drawn. The figure is printed under every bar.
  # Clamped at both ends: the undated are not a decade and can outnumber the fullest one,
  # which fills the bar rather than drawing past the top of the band.
  defp height(count, most), do: count |> share(most) |> max(4) |> min(100)

  # The narrowed phase: the values recede, the rows take over, and the choices are chips
  # in the rail. Same surface as the unnarrowed phase.
  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture, from `PluteusWeb.Pictures`"
  attr :selected, :list, required: true
  attr :standing, :map, required: true

  attr :acted, :any,
    default: nil,
    doc: "what the selection's last action did: `{:done, said}`, or `{:checking, said}`"

  attr :undo, :any, default: nil, doc: "the change just made, where it can be undone"
  attr :changed, :list, default: [], doc: "the changes made here before it, not undone"
  attr :principal_id, :string, required: true
  attr :principal_name, :string, default: nil
  attr :device_id, :string, default: nil, doc: "the device this page is open on"
  attr :profile, :any, required: true

  defp rows(assigns) do
    ~H"""
    <header class="mb-8">
      <h1
        id="surface-heading"
        tabindex="-1"
        class="text-title-lg font-medium text-on-surface-strong"
      >
        {showing(@surface)}{made_when(@surface.query)}
      </h1>
      <p id="rows-standing" class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@surface.total}</span>
        of {@surface.catalogue} {holdings(@surface.catalogue)}
        <span :if={uncredited_said?(@surface)}>
          · {@surface.uncredited} with nobody credited
        </span>
        · {in_order(@surface.query.mode)}
      </p>
    </header>

    <%!-- What an action did is said even where it left nothing here to list: a date set on
          every row of a list narrowed to a year can move them all out of it. --%>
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

    <%!-- Each Undo is named by the change it undoes as well as by its own word, so a list of
          them is not a list of buttons all called Undo. --%>
    <section
      :if={@changed != []}
      id="changed-together"
      aria-labelledby="changed-together-heading"
      class="mb-3 flex flex-col"
    >
      <h2
        id="changed-together-heading"
        class="text-body-sm font-medium text-on-surface-muted"
      >
        Changed together here
      </h2>
      <ul class="flex flex-col">
        <li
          :for={change <- @changed}
          id={"changed-#{change.id}"}
          class={[
            "flex min-h-target-touch flex-wrap items-center gap-x-3 gap-y-1 py-1",
            "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <p id={"changed-#{change.id}-said"} class="min-w-0 grow text-body-sm">
            <span class="text-on-surface-strong">{change_said(change)}</span>
            <span class="text-on-surface-muted">· by {change.by}, {change_day(change)}</span>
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

      <div>
        <label
          for="select-all"
          class="flex min-h-target-touch cursor-pointer items-center gap-2 border-b-[length:var(--sys-border-width-hairline)] border-border-subtle ps-[var(--sys-border-width-component)] text-body-sm text-on-surface-muted"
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
          {select_all(length(@surface.entries), @surface.total)}
        </label>

        <div :if={gridded?(@surface)} class="pt-3">
          <.grid
            surface={@surface}
            pictures={@pictures}
            selected={@selected}
            standing={@standing}
          />
        </div>

        <ol :if={not gridded?(@surface)} class="flex flex-col">
          <li :for={{id, at} <- Enum.with_index(@surface.entries, 1)}>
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
              selectable
              selected={id in @selected}
              standing={Map.get(@standing, id)}
            />
          </li>
        </ol>

        <.further id="rows-further" surface={@surface} />
      </div>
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

  defp none_listed(query) do
    if Query.narrowed?(query),
      do: "Nothing is held that is all of these at once. Removing one of them will widen it.",
      else: none_in(query.mode)
  end

  defp none_in("continue"),
    do: "You are part way through nothing. Anything you stop before its end is listed here."

  defp none_in("recently_added"), do: "Nothing is held."
  defp none_in("sets"), do: "Nobody has made a set."

  # §9.3's facet groups beside the results. A.9.3 makes a facet value a toggle button, so
  # each says whether it is on rather than leading somewhere: pressed where the query
  # carries it, with what the surface would hold with it pressed. An axis's absence is a
  # value of it like any other, and comes last.
  @grouped [
    {"category", "Kind"},
    {"decade", "When it was made"},
    {"person", "Who it credits"},
    {"place", "Where it was made"}
  ]

  attr :surface, :map, required: true

  defp facet_groups(assigns) do
    assigns = assign(assigns, :grouped, @grouped)

    ~H"""
    <section class="mt-10" aria-labelledby="further-heading">
      <h2 id="further-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
        Narrow this further
      </h2>
      <div class="flex flex-col gap-6">
        <div
          :for={{axis, heading} <- @grouped}
          id={"facet-#{axis}"}
          role="group"
          aria-labelledby={"facet-#{axis}-heading"}
        >
          <h3 id={"facet-#{axis}-heading"} class="text-body-md font-medium text-on-surface-strong">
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
            {nothing_on(axis, @surface.total)}
          </p>
        </div>
      </div>
      <div class="mt-6">
        <.inert_axes facets={@surface.facets} />
      </div>
    </section>
    """
  end

  # The values in the order a person reads each axis in: the decades along time, the rest
  # with what is pressed first and then most held, and the absence after them all. A
  # pressed value's count is what the surface holds now, which every other value's adds
  # to, so by count alone what was chosen would always come last.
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

  # What an axis says where none of what is shown records anything on it, with the
  # holdings as its subject: the household may well hold such things elsewhere.
  defp nothing_on("category", total),
    do: "No kind is recorded for any of these #{total} #{holdings(total)}."

  defp nothing_on("decade", total),
    do: "No date is recorded for any of these #{total} #{holdings(total)}."

  defp nothing_on("person", total),
    do: "None of these #{total} #{holdings(total)} credits anybody."

  defp nothing_on("place", total),
    do: "No place is recorded for any of these #{total} #{holdings(total)}."

  # A.4.3's chip at the small radius; pressed, it takes the engaged ground and the strong
  # edge, and the check says so in shape as well as in colour.
  defp toggle_face(true) do
    [
      "min-h-target-touch flex items-center gap-2 rounded-sm px-4 text-body-sm",
      "bg-fill-subtle-strong text-on-surface-strong",
      "border-[length:var(--sys-border-width-component)] border-border-strong"
    ]
  end

  defp toggle_face(false), do: [chip(), "text-on-surface-strong"]

  # §9.5's results are dense and scannable rather than image-led. Each row carries §6.2's
  # three slots, and the header says what order they are in.
  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture, from `PluteusWeb.Pictures`"
  attr :device_id, :string, default: nil

  defp results(%{surface: %{query: %{term: nil}}} = assigns) do
    ~H"""
    <header class="mb-8">
      <h1 class="text-title-lg font-medium text-on-surface-strong">Search</h1>
      <p class="mt-1 text-body-md text-on-surface-muted">
        Every name a holding carries is searched, along with its tracks' and the names of
        whoever it credits. Type what you are looking for in the search field.
      </p>
    </header>
    """
  end

  defp results(assigns) do
    ~H"""
    <header class="mb-8">
      <h1
        id="surface-heading"
        tabindex="-1"
        class="text-title-lg font-medium text-on-surface-strong"
      >
        Searched for “{@surface.query.term}”
      </h1>
      <p id="search-standing" class="mt-1 text-body-sm text-on-surface-muted">
        <span class="text-on-surface-strong">{@surface.total}</span> {searched_of(@surface)}
      </p>
    </header>

    <ol :if={@surface.entries != []} id="search-results" class="flex flex-col">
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
              Map.fetch!(@surface.names, id)
            )
          }
        />
      </li>
    </ol>

    <.further id="search-further" surface={@surface} />

    <p :if={@surface.entries == []} class="text-body-md text-on-surface-muted">
      No name held here contains “{@surface.query.term}”.
      <span :if={Query.narrowings(@surface.query) != []}>
        Removing a facet from the rail will search more widely.
      </span>
    </p>

    <%!-- A search that reached nothing has nothing to narrow, and its kinds band would
          report the catalogue empty when only the search is. --%>
    <section :if={@surface.entries != []} class="mt-10" aria-labelledby="further-heading">
      <h2 id="further-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
        Narrow this further
      </h2>
      <.kinds
        facet={@surface.facets["category"]}
        query={@surface.query}
        whole={@surface.catalogue}
      />
    </section>
    """
  end

  # How much of what the search was within it reached, and the order it lists them in.
  defp searched_of(surface) do
    "of #{surface.catalogue} #{holdings(surface.catalogue)}#{within(surface.query.mode)}, " <>
      ordered_by(surface.ordering)
  end

  # Everything is the whole catalogue, so a search of it is of the holdings and nothing
  # narrower; any other mode is a selection the figure is a part of.
  defp within("everything"), do: ""
  defp within(mode), do: " in #{String.downcase(mode_noun(mode))}"

  # §6.4: the ordering nomen where there is one, the resolved name where there is not, and
  # the surface says which.
  defp ordered_by(:resolved), do: "in order of their names"
  defp ordered_by(:ordering), do: "in order of the names each is filed under"

  defp ordered_by(:mixed),
    do: "in order of the name each is filed under, or of its name where it has none"

  defp holdings(1), do: "holding"
  defp holdings(_many), do: "holdings"

  # What the surface is showing, in the household's own words for it: the kinds it has
  # been narrowed to, where it has been. When they were made follows it in `made_when/1`.
  # The other axes stay in the rail.
  defp showing(surface) do
    case Map.get(surface.query.facets, "category", []) do
      [] ->
        mode_noun(surface.query.mode)

      kinds ->
        [first | rest] = kinds |> Enum.map(&kind_named/1) |> Enum.sort()
        in_words([first | Enum.map(rest, &within_a_phrase/1)])
    end
  end

  # A kind's name begins with a capital because it is shown alone; inside a phrase after
  # another it is a common noun, as "Documents and photographs".
  defp within_a_phrase(name) do
    {first, rest} = String.split_at(name, 1)
    String.downcase(first) <> rest
  end

  # When what is shown was made, where the surface is narrowed by it: "Scans from the
  # 1940s". The decade and the year are two axes and both narrow, so each is its own phrase.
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

  # How many of what is shown credit nobody, which the rows cannot say for themselves: a
  # row crediting nobody says only what it is.
  defp uncredited_said?(surface), do: surface.uncredited > 0

  # The order the rows are in, as `Pluteus.Browse.Entries` lists them.
  defp in_order("recently_added"), do: "most recently arrived first"
  defp in_order("continue"), do: "most recently left off first"
  defp in_order(_by_identifier), do: "in the order they were catalogued"

  defp kind_named(value) do
    if value == Entries.none(),
      do: Chrome.absent("category"),
      else: Surfaces.category_icon(value).name
  end

  defp mode_noun(mode) do
    {_slug, noun, _glyph, _what, _at} = Enum.find(Chrome.modes(), &(elem(&1, 0) == mode))

    noun
  end

  defp in_words([one]), do: one

  defp in_words(several),
    do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)

  # As many kinds as a phone shows before Every kind: two rows of the band's two columns.
  @on_a_phone 4

  # The kinds band: every category the catalogue holds, with what selecting it would
  # leave. Ordered by count descending, which the header states.
  #
  # Each value narrows the query the surface is showing rather than starting a new one,
  # because its count is what it would leave of *this* query: a link that dropped the mode
  # or the other facets would follow somewhere its own count does not describe.
  attr :facet, :any, required: true
  attr :query, Query, required: true

  attr :whole, :integer,
    required: true,
    doc: "how many the mode holds unnarrowed, which each kind's bar is a share of"

  attr :every, :boolean,
    default: true,
    doc: "whether every kind is drawn below the rail's breakpoint, or the first few and a way on"

  # A holding no kind is recorded for is in the total and in no tile: the Unfinished band's
  # door is where it is counted and opened, so the tiles are the kinds alone.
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
      <h2 id="kinds-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
        By kind
      </h2>
      <p :if={@unkinded == 0} class="text-body-md text-on-surface-muted">
        Nothing is held, so there are no kinds to go by.
      </p>
      <p :if={@unkinded > 0} class="text-body-md text-on-surface-muted">
        Nothing held here says what kind it is.
      </p>
    </section>
    """
  end

  defp kind_band(assigns) do
    ~H"""
    <section aria-labelledby="kinds-heading">
      <div class="flex flex-wrap items-baseline gap-x-3">
        <h2 id="kinds-heading" class="text-title-md font-medium text-on-surface-strong">By kind</h2>
        <p class="text-body-sm text-on-surface-muted">Most held first.</p>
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
      <%!-- Below the rail's breakpoint the first few kinds stand for the band and the rest
            are one press on, so the doors beneath are not a screen away. --%>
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

  # The glyph identifies the category; the colour groups it by broad class. The bar is
  # the count as a share of everything the mode holds, so it says how much of the
  # catalogue the kind is.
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
        "flex flex-col gap-3 rounded-md p-4",
        "bg-fill-subtle hover:bg-fill-subtle-strong",
        "border-[length:var(--sys-border-width-component)]",
        "border-border-component hover:border-border-component-strong"
      ]}
    >
      <span class="flex items-center gap-3">
        <.icon name={@mark.glyph} class={[hue(@mark.class), "shrink-0"]} />
        <span class="min-w-0 grow break-words text-body-md text-on-surface-strong">
          {@mark.name}
        </span>
        <span class="text-title-sm text-on-surface-strong">{@count}</span>
      </span>
      <span class="block h-1 overflow-hidden rounded-full bg-surface-overlay">
        <span class={["block h-full", bar(@mark.class)]} style={"width: #{@share}%"}></span>
      </span>
    </.link>
    """
  end

  # A.4.3: a value offered to narrow by is a chip, at the small radius; the pill is for a
  # facet already applied, which the query's own chips draw.
  defp chip do
    [
      "min-h-target-touch flex items-center gap-2 rounded-sm px-4 text-body-sm",
      "bg-fill-subtle hover:bg-fill-subtle-strong",
      "border-[length:var(--sys-border-width-component)]",
      "border-border-component hover:border-border-component-strong"
    ]
  end

  defp share(_count, 0), do: 0
  defp share(count, most), do: round(count / most * 100)

  # §12.1 puts a photograph on a grid rather than in a list, and §12.2 keeps a cover out
  # of one: the photograph is the picture, so a tile asks the holding itself. Where every
  # entry on the surface is a category the registry tiles, the rows become one grid.
  #
  # Continue is always rows.
  defp gridded?(%{continue: %{}}), do: false

  defp gridded?(surface) do
    surface.entries != [] and
      Enum.all?(surface.entries, &Surfaces.gridded?(surface.categories[&1]))
  end

  # §12.1's justified grid: a tile is as wide as its own shape, so a row fills the width
  # and everything in it is one height. The shapes are §11.2's reserved boxes, which is
  # what settles a row's height before any image arrives (criterion 28).
  #
  # A row is full once its shapes reach this width against their height: about three
  # photographs, which is what the board draws.
  @row 3.6

  attr :surface, :map, required: true
  attr :pictures, :map, required: true, doc: "each entry's picture, from `PluteusWeb.Pictures`"
  attr :selected, :list, required: true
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
            selected={id in @selected}
            standing={Map.get(@standing, id)}
            position={position(@at[id], @surface)}
            absent={absent_on_tile(@surface, id)}
          />
        </div>

        <%!-- What a row short of a full one would otherwise stretch into. Without it the
              last row's tiles take the width of three and stand half a page tall. --%>
        <div :if={filled < @full} aria-hidden="true" style={"flex: #{@full - filled} 0 0%"}></div>
      </li>
    </ul>
    """
  end

  # What a tile does not hold that it would otherwise show, each in its §5.2 state: a date
  # nothing records, which the derivation record or a person's assertion may say more of,
  # and a shape no probe has measured, which leaves the tile at the ratio §20 assumes and
  # is said rather than drawn as though it were the picture's own.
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

  # A holding whose shape nothing has recorded and whose category §20 gives no figure for
  # still has to take a width, and a square is the one shape that favours no orientation.
  defp shape(surface, id), do: reserved(surface, id) || 1.0

  # §11.2's reserved box, so a row does not reflow as its images arrive. The residual
  # tile of a row decides the row, so it carries a ratio too.
  defp reserved(surface, id) do
    Geometry.reserve(surface.geometry[surface.borne[id]], surface.categories[id])
  end

  attr :res, :string, required: true
  attr :at, :string, required: true
  attr :name, :string, required: true
  attr :mark, :any, required: true
  attr :picture, :map, default: nil, doc: "its picture, from `PluteusWeb.Pictures`"
  attr :reserved, :any, default: nil
  attr :selected, :boolean, required: true
  attr :standing, :any, default: nil, doc: "what is known of its bytes"
  attr :position, :string, required: true, doc: "where it is in the window, and of how many"
  attr :absent, :list, default: [], doc: "what it does not hold, each with its state"

  # §17.6: each tile carries its place in the rendered window and the size of the set, as
  # the description of its link, so it is read with the name rather than as a stop of
  # its own.
  #
  # A tile is selected by its own box, as a row is: a native checkbox beside the link
  # rather than inside it, since a control within a link is reachable by neither keyboard
  # path, and before it, so a person meets it first as they do on a row. It sits over the
  # picture's starting corner on a ground of its own, so it reads over a light picture and
  # a dark one alike.
  #
  # A selected tile's picture takes the strong outline as well as the box being checked:
  # an outline takes no room, so nothing in the row moves when one is chosen, and it is
  # drawn under forced colours, where a ground would not be (A.2.7).
  defp tile(assigns) do
    ~H"""
    <div class="relative flex flex-col gap-2">
      <label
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

  # The play control is a button beside the link, not inside it: a control within a link
  # is reliably reachable by neither keyboard path. It is there only where the category's
  # primary surface runs a medium against a clock — a document is read and a photograph
  # looked at, and neither has a position to start from.
  attr :res, :string, required: true
  attr :at, :string, required: true
  attr :name, :string, required: true
  attr :category, :string, default: nil
  attr :plays?, :boolean, required: true

  attr :left_off, :map,
    default: nil,
    doc: "in Continue, what the row goes back to, from `Pluteus.Browse.Continue.describe/2`"

  attr :device_id, :string, default: nil, doc: "the device this page is open on"
  attr :members, :integer, default: nil
  attr :credited, :list, default: []
  attr :picture, :map, default: nil, doc: "its cover, from `PluteusWeb.Pictures`"
  attr :format, :string, default: nil
  attr :in_sets, :list, default: [], doc: "the household's sets it is kept in, and where"

  attr :alike, :string,
    default: nil,
    doc: "§6.2's disambiguator, where another result is shown by the same name"

  attr :matched, :string,
    default: nil,
    doc: "§6.2's matched nomen, where a search reached this through a name not shown"

  attr :selectable, :boolean, default: false
  attr :selected, :boolean, default: false
  attr :standing, :any, default: nil, doc: "what is known of its bytes, where it is selectable"
  attr :position, :string, required: true, doc: "where it is in the window, and of how many"

  # §17.6: a row carries its place in the rendered window and the size of the set as the
  # description of its link, as a tile does.
  #
  # A selected row carries the engaged ground and the strong starting edge, and the others are
  # padded by the edge's width so nothing moves when one is chosen.
  defp row(assigns) do
    assigns = assign(assigns, :mark, mark(assigns.category))

    ~H"""
    <div class={[
      "flex items-center gap-2 pe-2",
      "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle",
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
          <%!-- Wrapped, not truncated: what tells two editions of one name apart comes last,
                and a phone's width would cut exactly that. --%>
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
          "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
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
          "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
          "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong"
        ]}
      >
        <.icon name="hero-x-mark-mini" />
      </button>
    </div>
    """
  end

  # Whether what the row opens runs against a clock. One no kind is recorded for is not
  # offered as something to play.
  defp plays?(surface, id) do
    %{category: category} = opened(surface, id)
    category != nil and Surfaces.plays?(category)
  end

  # Where an entry is in the window, and how many there are in all.
  defp position(at, surface) do
    "#{at} of #{length(surface.entries)} shown, of #{surface.total} #{holdings(surface.total)}"
  end

  attr :id, :string, required: true
  attr :surface, :map, required: true

  # §17.6's explicit control, which depends on no scrolling: the window widens by a step
  # from where it ends, and the line beside it says how much of the whole is shown. Absent
  # once every entry is.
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

  # This surface's address, showing as many as that.
  defp shown_further(query, shown) do
    query
    |> Chrome.address()
    |> URI.parse()
    |> URI.append_query(URI.encode_query(%{"shown" => shown}))
    |> URI.to_string()
  end

  # A selection is of the rows shown, so where the surface shows a page of more, the box
  # says it takes the ones shown rather than all of them.
  defp select_all(shown, shown), do: "Select all #{shown}"
  defp select_all(shown, _total), do: "Select the #{shown} shown"

  # A kind nothing recorded, said in words where the kind would have gone (§5.3), with
  # A.8.8's marker where the glyph goes.
  defp mark(nil), do: :unkinded
  defp mark(category), do: Surfaces.category_icon(category)

  defp glyph(:unkinded), do: "state-not-yet-examined"
  defp glyph(mark), do: mark.glyph

  defp ink(:unkinded), do: "text-on-surface-muted"
  defp ink(mark), do: hue(mark.class)

  defp kind(:unkinded, _members), do: Absence.words("not_yet_examined")
  defp kind(mark, members), do: "#{mark.one}#{gathered(mark, members)}"

  # Which of the household's sets it is kept in and where, then who it is by, then what it
  # is, then what it is held as. The last is what tells two editions of one book apart:
  # both are documents by nobody, and one is an EPUB and the other plain text. It is absent
  # where the entry's assets agree on no one format.
  defp said(in_sets, credited, mark, members, format) do
    (Enum.map(in_sets, &"#{&1.position} of #{&1.of} in #{Words.isolated(&1.name)}") ++
       [said(credited, mark, members), format])
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp said([], mark, members), do: kind(mark, members)

  defp said(credited, mark, members),
    do: "#{Enum.map_join(credited, ", ", &Words.isolated/1)} · #{kind(mark, members)}"

  # At the size the row draws, over the glyph that stands for it.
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

  # Only where the category names what it gathers.
  defp gathered(%{members: nil}, _count), do: ""
  defp gathered(_mark, nil), do: ""
  defp gathered(%{members: noun}, 1), do: " · 1 #{String.trim_trailing(noun, "s")}"
  defp gathered(%{members: noun}, count), do: " · #{count} #{noun}"

  defp hue(class), do: Picture.hue(class)

  # Complete literals: a class built from a value generates no rule and renders colourless.
  defp bar("video"), do: "bg-class-video forced-color-adjust-none"
  defp bar("audio"), do: "bg-class-audio forced-color-adjust-none"
  defp bar("image"), do: "bg-class-image forced-color-adjust-none"
  defp bar("text"), do: "bg-class-text forced-color-adjust-none"
  defp bar("software"), do: "bg-class-software forced-color-adjust-none"
  defp bar("package"), do: "bg-class-package forced-color-adjust-none"

  # As many people as the band shows before the rest become one link. The People mode is
  # where they all are, so this is a door's share and not a limit on who is reachable.
  #
  # Every place is offered, the fullest first.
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
      <h2 id="people-heading" class="text-title-md font-medium text-on-surface-strong">
        By who and where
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
        Nothing here credits anybody.
      </p>

      <p :if={@places_offered == [] and @total > 0} class="mt-3 text-body-sm text-on-surface-muted">
        No place is recorded for any of these {@total} {holdings(@total)}.
      </p>
    </section>
    """
  end

  defp offered(facet), do: facet |> recorded() |> Enum.sort_by(&(-elem(&1, 1)))

  # One door reports no figure. A count of what one person has looked at is the first
  # thing on a surface another could hold against them.
  attr :doors, :list, required: true

  defp unfinished(assigns) do
    ~H"""
    <section aria-labelledby="unfinished-heading">
      <h2 id="unfinished-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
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

  defp door_label("nothing_you_have_looked_at"), do: "Nothing you have looked at"
  defp door_label("unverified"), do: "Unverified"
  defp door_label("no_date_recorded"), do: "No date recorded"
  defp door_label("no_kind_recorded"), do: "No kind recorded"
  defp door_label("needs_a_decision"), do: "Needs a decision"

  # Two are about what a tool found rather than about the catalogue's shape, and findings
  # have their own surface, so those two lead there. Two are an axis's absence, and open
  # the holdings recording nothing on it. The last is the person's own looking.
  defp door_at("unverified"), do: ~p"/findings"
  defp door_at("needs_a_decision"), do: ~p"/findings"
  defp door_at("no_date_recorded"), do: ~p"/everything?#{[decade: Entries.none()]}"
  defp door_at("no_kind_recorded"), do: ~p"/everything?#{[category: Entries.none()]}"
  defp door_at("nothing_you_have_looked_at"), do: ~p"/everything?#{[looked: "no"]}"

  # Each door's glyph says what kind of unfinished it is. The person's own looking has
  # none: it is not a state of the holdings.
  defp glyph_of("unverified"), do: {"integrity-overdue-mini", "text-status-warning"}
  defp glyph_of("needs_a_decision"), do: {"hero-exclamation-triangle-mini", "text-status-error"}
  defp glyph_of("no_date_recorded"), do: {"hero-clock-mini", "text-on-surface-muted"}
  defp glyph_of("no_kind_recorded"), do: {"state-not-yet-examined-mini", "text-on-surface-muted"}
  defp glyph_of("nothing_you_have_looked_at"), do: nil

  # What a shut door says. Each states the absence its own figure measures.
  defp door_shut("nothing_you_have_looked_at"),
    do: "There is nothing here you have not looked at."

  defp door_shut("unverified"), do: "Nothing is overdue for verification."
  defp door_shut("no_date_recorded"), do: "Everything held states when it was made."
  defp door_shut("no_kind_recorded"), do: "Everything held states what kind it is."
  defp door_shut("needs_a_decision"), do: "No pair is waiting on a decision."

  # An axis that offers nothing is still named, and carries why. The reason is the axis's
  # own: axes do not answer nothing for the same reason.
  attr :facets, :map, required: true

  defp inert_axes(assigns) do
    ~H"""
    <section aria-labelledby="inert-heading">
      <h2 id="inert-heading" class="mb-3 text-title-md font-medium text-on-surface-strong">
        Other axes
      </h2>
      <ul class="flex flex-col gap-2">
        <li :for={{axis, {:inert, why}} <- elsewhere(@facets)}>
          <div class={[
            "rounded-md px-4 py-3",
            "border-[length:var(--sys-border-width-component)] border-border-subtle",
            "bg-surface-raised"
          ]}>
            <p class="text-body-md text-on-surface-muted">{axis_noun(axis)}</p>
            <p class="mt-1 text-body-sm text-on-surface-muted">{why}</p>
          </div>
        </li>
      </ul>
    </section>
    """
  end

  defp elsewhere(facets), do: Enum.sort(facets)

  defp axis_noun("person"), do: "People"
  defp axis_noun("place"), do: "Places"
  defp axis_noun("decade"), do: "Decades"
  defp axis_noun("language"), do: "Languages"

  # A door with somewhere to go is a link. One without is rendered disabled and carries why.
  attr :at, :string, default: nil
  attr :label, :string, required: true
  attr :count, :any, default: nil
  attr :open, :boolean, default: true
  attr :glyph, :any, default: nil, doc: "the glyph and its ink, where the door has one"
  attr :why, :string, required: true

  # Nothing behind it and nowhere to go are different, and a door says which. Both are
  # disabled.
  defp door(%{open: false} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"door-#{slug(@label)}"}
      aria-describedby={"door-#{slug(@label)}-why"}
      class={[door_face(), "w-full text-start disabled:opacity-100"]}
    >
      <.door_glyph glyph={@glyph} />
      <span class="grow text-on-surface-muted">{@label}</span>
      <span :if={@count} class="font-mono text-caption text-on-surface-muted">{@count}</span>
    </button>
    <p id={"door-#{slug(@label)}-why"} class="sr-only">{@why}</p>
    """
  end

  defp door(%{at: nil} = assigns) do
    ~H"""
    <button
      type="button"
      disabled
      id={"door-#{slug(@label)}"}
      aria-describedby={"door-#{slug(@label)}-why"}
      class={[door_face(), "w-full text-start disabled:opacity-100"]}
    >
      <.door_glyph glyph={@glyph} />
      <span class="grow text-on-surface-strong">{@label}</span>
      <span :if={@count} class="font-mono text-caption text-on-surface-strong">{@count}</span>
    </button>
    <p id={"door-#{slug(@label)}-why"} class="sr-only">
      {@label} has no surface to open onto.
    </p>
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
      "min-h-target-touch flex items-center gap-3 rounded-md px-4 text-body-sm",
      "bg-fill-subtle hover:bg-fill-subtle-strong",
      "border-[length:var(--sys-border-width-component)]",
      "border-border-component hover:border-border-component-strong"
    ]
  end

  defp slug(label), do: label |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")
end
