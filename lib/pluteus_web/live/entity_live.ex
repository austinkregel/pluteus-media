defmodule PluteusWeb.EntityLive do
  @moduledoc """
  The interface page every res that has one shares ([spec-10] §8.4, §9.1).

  One template serves every res that has an interface page (§8.4). A res has one address
  (§10.1), so one module serves the kinds §9.1 names. The kind decides what a band holds.

  A band with nothing in it is absent (§8.4). An absent field is said in words where its
  value would go (§5.2). Labels use the interface's words, such as versions, editions and
  copies, not the model's (§8.5).

  Every focusable carries a stable identity derived from what it points at (§17.7). The
  live region is rendered on every mount and is empty until something happens.
  """

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Agents.Page, as: AgentPage
  alias Pluteus.Annotations
  alias Pluteus.Annotations.Derivation
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.DeepLink
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Representative
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Selection
  alias Pluteus.Catalog.WorkTypes
  alias Pluteus.Dedup
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Music.SongPage
  alias Pluteus.Playback
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Registry
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Representation
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Serials
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.AgentPairs
  alias PluteusWeb.BadRequestError
  alias PluteusWeb.Chrome
  alias PluteusWeb.Deciding
  alias PluteusWeb.GoneError
  alias PluteusWeb.Interface
  alias PluteusWeb.Members
  alias PluteusWeb.Native
  alias PluteusWeb.NotFoundError
  alias PluteusWeb.Pairs
  alias PluteusWeb.Pictures
  alias PluteusWeb.Surfaces.Agent
  alias PluteusWeb.Surfaces.Listening
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Surfaces.Song
  alias PluteusWeb.TrackPairs
  alias PluteusWeb.TransportLive
  alias PluteusWeb.Words

  # §5.2's absences are each said in words; a state with none raises. Band 5 is structure
  # and band 6 is connections (§8.4). Labels are the interface's words, not the model's
  # (§8.5).
  @structure %{
    "work" => "A version of",
    "expressions" => "Versions",
    "manifestations" => "Editions",
    "manifestation" => "Edition",
    "items" => "Copies",
    "digital_items" => "Files held",
    "digital_item" => "File",
    "assets" => "Stored copies",
    "parts" => "Parts",
    "wholes" => "Part of",
    "aggregates" => "Collects",
    "aggregated_by" => "Collected in",
    "target" => "Addresses"
  }

  @connections %{
    "creators" => "Created by",
    "created" => "Created",
    "credited_as" => "Credited on",
    "names" => "Names",
    "place_of_capture" => "Taken in"
  }

  @doc """
  Every relation the page places, with the band it goes in and the label it is said by.
  """
  @spec relations() :: %{String.t() => {1..7, String.t()}}
  def relations do
    Map.merge(
      Map.new(@structure, fn {relation, label} -> {relation, {5, label}} end),
      Map.new(@connections, fn {relation, label} -> {relation, {6, label}} end)
    )
  end

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    principal_id = socket.assigns.principal_id
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    # A picture being made, or failing to be, changes what the page draws of it.
    if connected?(socket), do: :ok = Presentation.subscribe()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_id, principal_id)
     |> assign(:principal_name, Interface.principal_name(principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:transport, Interface.transport(session))
     |> assign(:device_id, session["device_id"])
     |> assign(:announcement, "")}
  end

  # The res is read here, not at mount. A live navigation keeps this process and changes
  # only the parameters.
  #
  # Refusals (§9.1): a selector is read before the res is looked up. A selector naming no
  # type, or one invalid at the kind's level, is malformed whatever the res's state.
  # `PluteusWeb.Representation` answers these as problem documents for the same address.
  #
  # The kind is read from the address (§9.1). The session is built once, by the request that
  # established the socket, and carries no kind.
  @impl Phoenix.LiveView
  def handle_params(%{"id" => id} = params, uri, socket) do
    kind = kind!(uri)
    profile = socket.assigns.profile

    selector = selected!(kind, params)
    res = held!(id, kind)
    representation = Representation.of(res, profile)
    address = selector && address(kind, res, selector)
    unit = selector && unit(selector)
    extent = extent(res, unit)
    members = members(res, socket.assigns.principal_id, profile)

    {:noreply,
     socket
     |> assign(:res, res)
     |> assign(:representation, representation)
     |> assign(:annotations, annotations(res, profile))
     |> assign(:action, action(res, socket.assigns.principal_id, profile))
     |> assign(:surface_at, surface_at(res))
     |> assign(:noun, ComposedName.noun(res.kind))
     |> assign(:category, category(res))
     |> assign(:addresses, addresses(representation, profile))
     |> assign(:medium, medium(res))
     |> assign(:agent_page, agent_page(res, socket.assigns.principal_id, profile))
     |> assign(:agent_decisions, agent_decisions(res, profile))
     |> assign(:same_agent, nil)
     |> assign(:same_track, nil)
     |> assign(:song_page, song_page(res, socket.assigns.principal_id, profile))
     |> assign(versions_open: false, kinds_open: false, tie_dismissed: false)
     |> assign(deciding: %{}, cards: %{}, decided: nil)
     |> assign(order: :oldest, naming: false, named: nil, writing: false)
     |> assign(:members, members)
     |> assign(:members_word, members_word(res))
     |> assign(:carry_on, carry_on(members))
     |> assign(:address, address)
     |> assign(:placed?, is_nil(unit) or not is_nil(extent))
     |> assign(:mark, mark(address, extent))
     |> assign(:kind, kind)
     |> assign(:whole, "/#{Native.paths()[kind]}/#{res.id}")
     |> pictured()}
  end

  # The pictures the page shows: each of an agent's holdings by the cover held beside it,
  # and each held member of a serial by its key frame where it moves (§11.3).
  defp pictured(socket) do
    %{agent_page: page, members: members} = socket.assigns

    holdings =
      if page, do: for(%{holdings: held} <- page.groups, h <- held, do: {h.id, h.cover}), else: []

    moving = for %{held?: true, manifestation_id: id} <- members, do: {id, id}

    socket
    |> assign(:holding_pictures, Pictures.of(holdings, "image-320"))
    |> assign(:member_pictures, Pictures.of(moving, Map.fetch!(Registry.key_frame(), "name")))
  end

  # Each picture attempt that ends is announced to every page. Only this page's own pictures
  # change what it draws.
  @impl Phoenix.LiveView
  def handle_info({:presentation, subject}, socket) do
    %{holding_pictures: holdings, member_pictures: members} = socket.assigns

    if MapSet.member?(Pictures.subjects(holdings), subject) or
         MapSet.member?(Pictures.subjects(members), subject),
       do: {:noreply, pictured(socket)},
       else: {:noreply, socket}
  end

  # The route was built from the same table as `Native.kind_at/1`. A path it cannot name
  # raises `NotFoundError`.
  defp kind!(uri) do
    segments = uri |> URI.parse() |> Map.fetch!(:path) |> String.split("/", trim: true)

    Native.kind_at(segments) ||
      raise NotFoundError, message: "nothing of any kind is addressed at #{uri}"
  end

  # Agent kinds (spec-01 §3.1).
  @agents [:artist, :person, :collective_agent]

  # A band shows this many. The rest become one link to the whole, which is reachable by the
  # same query on the holdings surface (§9.4).
  @shown 12

  # An agent's page draws its own bands: what the agent is credited on, grouped by what each
  # holding is.
  defp agent_page(%Res{kind: kind} = res, principal_id, profile) when kind in @agents,
    do: AgentPage.of(res, principal_id, profile)

  defp agent_page(_another_kind, _principal_id, _profile), do: nil

  # Decisions that this agent and another are one (spec-03 §8.3), as the findings surface
  # draws them, said where the agent is shown so they can be changed ([spec-10] §15.4).
  defp agent_decisions(%Res{kind: kind, id: id}, profile) when kind in @agents do
    for candidate <- AgentPairs.decided_on(id) do
      card = Pairs.card(candidate, profile)
      Map.put(card, :said, AgentPairs.decision_said(card, id, profile))
    end
  end

  defp agent_decisions(_another_kind, _profile), do: []

  # What the page is drawn from, read again once something on it has changed.
  defp shown(%{assigns: %{song_page: page}} = socket) when not is_nil(page),
    do: song_shown(socket)

  defp shown(socket) do
    %{res: res, principal_id: principal, profile: profile} = socket.assigns

    socket
    |> assign(:agent_page, agent_page(res, principal, profile))
    |> assign(:agent_decisions, agent_decisions(res, profile))
    |> pictured()
  end

  # A pair this page shows a decision about: one of a song's, or one of an agent's.
  defp shown_pair!(socket, id) do
    %{song_page: page, agent_decisions: decisions} = socket.assigns
    also = if page, do: Enum.map(page.also, & &1.candidate), else: []
    decided = Enum.map(decisions, & &1.candidate)

    Enum.find(also ++ decided, &(&1.id == id)) ||
      raise ArgumentError, "#{id} is not a decision this page shows"
  end

  # A song's bands are about the recording that plays for this person (§8.1).
  defp song_page(%Res{kind: :work, id: id}, principal_id, profile) do
    if SongPage.drawn?(id), do: SongPage.of(id, principal_id, profile)
  end

  defp song_page(_another_kind, _principal_id, _profile), do: nil

  defp song_shown(socket) do
    %{res: res, principal_id: principal, profile: profile} = socket.assigns

    assign(socket, :song_page, SongPage.of(res.id, principal, profile))
  end

  # §8.1: Play acts on the recording the selection gives this person, and Queue puts the
  # same one at the end of their queue without starting it.
  @impl Phoenix.LiveView
  def handle_event("song-play", _params, socket),
    do: song_played(socket, &Playback.play/4, "Playing.")

  def handle_event("song-queue", _params, socket),
    do: song_played(socket, &Playback.enqueue/4, "Queued.")

  def handle_event("song-versions", _params, socket),
    do: {:noreply, update(socket, :versions_open, &(not &1))}

  # §8.1's answer, recorded as this person's and nobody else's (§14.5). Only a recording
  # the page offered may be chosen.
  def handle_event("song-choose", %{"expression" => expression}, socket) do
    %{song_page: page, principal_id: principal} = socket.assigns

    unless Enum.any?(page.versions, &(&1.expression_id == expression and &1.places != [])) do
      raise ArgumentError, "#{expression} is not a recording this page offered"
    end

    {:ok, _chosen} = Selection.choose(principal, page.work_id, expression)

    {:noreply,
     socket |> song_shown() |> assign(:announcement, "That one plays for you from now on.")}
  end

  def handle_event("song-tie-yes", _params, socket) do
    %{song_page: page, principal_id: principal} = socket.assigns
    {:ok, _chosen} = Selection.choose(principal, page.work_id, page.selection.expression.id)

    {:noreply,
     socket |> song_shown() |> assign(:announcement, "That one plays for you from now on.")}
  end

  def handle_event("song-tie-another", _params, socket),
    do: {:noreply, assign(socket, versions_open: true, tie_dismissed: true)}

  def handle_event("song-tie-unknown", _params, socket),
    do: {:noreply, assign(socket, :tie_dismissed, true)}

  def handle_event("song-say-kind", _params, socket),
    do: {:noreply, update(socket, :kinds_open, &(not &1))}

  # spec-01 §6.5's performance, said of the recording that plays and attributed to whoever
  # said it ([spec-10] §15.3). Not said removes what was said. Only a value the registry's
  # vocabulary admits is offered, and anything else raises.
  def handle_event("song-kind", %{"kind" => kind}, socket) do
    %{song_page: page, principal_id: principal} = socket.assigns

    value =
      cond do
        kind == "unsaid" -> nil
        kind in WorkTypes.vocabulary("performance") -> kind
        true -> raise ArgumentError, "#{inspect(kind)} is not a kind this page offers"
      end

    {:ok, _revised} =
      Actor.as(principal, fn ->
        Representative.revise(
          :expression,
          page.playing.expression_id,
          %{"performance" => value},
          principal
        )
      end)

    said =
      if value,
        do: "Recorded: #{Surfaces.recording_kind(value).one}.",
        else: "Recorded: not said."

    {:noreply, socket |> song_shown() |> assign(kinds_open: false, announcement: said)}
  end

  # "Not right?" beside a decision that two recordings are one song opens the decision panel
  # (§15.4).
  def handle_event("decide-how", %{"id" => id}, socket) do
    %{principal_id: principal, profile: profile} = socket.assigns
    candidate = shown_pair!(socket, id)

    if Map.has_key?(socket.assigns.deciding, id) do
      {:noreply, update(socket, :deciding, &Map.delete(&1, id))}
    else
      card = Pairs.card(candidate, profile)

      {:noreply,
       socket
       |> update(:cards, &Map.put(&1, id, card))
       |> update(:deciding, &Map.put(&1, id, Deciding.open(card, principal)))}
    end
  end

  def handle_event("cancel", %{"id" => id}, socket),
    do: {:noreply, update(socket, :deciding, &Map.delete(&1, id))}

  def handle_event("deciding", %{"pair" => id} = params, socket) do
    card = Map.fetch!(socket.assigns.cards, id)
    principal = socket.assigns.principal_id

    {:noreply,
     update(socket, :deciding, fn deciding ->
       Map.update!(deciding, id, &Deciding.changed(&1, card, params, principal))
     end)}
  end

  def handle_event("decide", %{"pair" => id} = params, socket) do
    card = Map.fetch!(socket.assigns.cards, id)

    case Deciding.decide(card, params, socket.assigns.principal_id) do
      {:ok, notice} ->
        socket |> update(:deciding, &Map.delete(&1, id)) |> after_deciding(notice)

      {:error, :decided_meanwhile} ->
        {:noreply,
         socket
         |> shown()
         |> put_flash(:error, "Someone decided these while this page was open.")}
    end
  end

  # Raising a same-agent pair (spec-03 §8.3) starts here. The pair is decided on the findings
  # surface. The finder offers the other agents whose names match what was typed.
  def handle_event("same-agent", _params, socket) do
    same =
      if socket.assigns.same_agent,
        do: nil,
        else: %{typed: "", found: "", offers: [], said: ""}

    {:noreply, assign(socket, :same_agent, same)}
  end

  # What was found is said beside the field and announced (§17.7).
  def handle_event("same-agent-find", %{"typed" => typed}, socket) do
    %{res: res, profile: profile} = socket.assigns
    found = String.trim(typed)
    {offers, total} = AgentPairs.offers(res.id, found, profile)
    said = AgentPairs.found_said(found, offers, total, res.kind)

    {:noreply,
     socket
     |> assign(:same_agent, %{typed: typed, found: found, offers: offers, said: said})
     |> assign(:announcement, said)}
  end

  def handle_event("same-agent-raise", %{"id" => id}, socket) do
    %{res: res, principal_id: principal, same_agent: %{offers: offers}} = socket.assigns

    case Enum.find(offers, &(&1.id == id)) do
      %{refused: nil} -> :ok
      _refused_or_never_offered -> raise ArgumentError, "#{id} is not an agent this page offered"
    end

    case Dedup.propose(res.id, id, principal) do
      {:ok, pair} ->
        {:noreply, push_navigate(socket, to: ~p"/findings?#{[pair: pair.id]}")}

      {:error, {:already_decided, :distinct}} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "These two were decided not to be the same, so they are not raised again."
         )}
    end
  end

  # Raises a same-track pair. When the recording is held as one track, that track is the
  # first side of the pair; when it is held as several, the person chooses which.
  def handle_event("same-track", _params, socket) do
    same =
      if socket.assigns.same_track do
        nil
      else
        own = TrackPairs.own(socket.assigns.song_page)

        this =
          case own do
            [%{id: id}] -> id
            _several -> nil
          end

        %{typed: "", found: "", offers: [], said: "", total: 0, own: own, this: this}
      end

    {:noreply, assign(socket, :same_track, same)}
  end

  def handle_event("same-track-this", %{"this" => this}, socket) do
    same = socket.assigns.same_track

    unless Enum.any?(same.own, &(&1.id == this)) do
      raise ArgumentError, "#{this} is not a track of this recording the page offered"
    end

    {:noreply, socket |> assign(:same_track, %{same | this: this}) |> found_tracks(same.typed)}
  end

  def handle_event("same-track-find", %{"typed" => typed}, socket),
    do: {:noreply, found_tracks(socket, typed)}

  def handle_event("same-track-raise", %{"id" => id}, socket) do
    %{principal_id: principal, same_track: %{offers: offers, this: this}} = socket.assigns

    case {this, Enum.find(offers, &(&1.id == id))} do
      {this, %{refused: nil}} when is_binary(this) ->
        :ok

      _unready_refused_or_never_offered ->
        raise ArgumentError, "#{id} is not a track this page offered"
    end

    case Actor.as(principal, fn -> Dedup.propose(this, id, principal) end) do
      {:ok, pair} ->
        {:noreply, push_navigate(socket, to: ~p"/findings?#{[pair: pair.id]}")}

      # Decided by someone else while the finder was open.
      {:error, {:already_decided, _decision}} ->
        {:noreply,
         socket
         |> found_tracks(socket.assigns.same_track.typed)
         |> put_flash(:error, "Someone decided these two while this page was open.")}
    end
  end

  def handle_event("agent-play", _params, socket), do: play_all(socket, :in_order)
  def handle_event("agent-shuffle", _params, socket), do: play_all(socket, :shuffled)

  def handle_event("agent-order", _params, socket) do
    order = if socket.assigns.order == :oldest, do: :newest, else: :oldest

    {:noreply, assign(socket, :order, order)}
  end

  # A name is corrected where it is shown (§15.1). The household's name is stored beside the
  # name the files gave, which is kept, and it takes precedence in resolution (spec-01 §7.4).
  # It has no assigner (spec-01 §7.3).
  def handle_event("name-it", _params, socket),
    do: {:noreply, assign(socket, naming: true, named: nil)}

  def handle_event("leave-name", _params, socket), do: {:noreply, assign(socket, :naming, false)}

  def handle_event("rename", %{"name" => name}, socket) do
    %{principal_id: principal, res: res, profile: profile} = socket.assigns

    case String.trim(name) do
      "" ->
        {:noreply, put_flash(socket, :error, "A name has to say something.")}

      name ->
        {:ok, _nomen} =
          Actor.as(principal, fn -> Catalog.name_for_household(res.id, name, principal) end)

        said = "Named #{Words.isolated(name)}."

        {:noreply,
         socket
         |> assign(naming: false, named: said, announcement: said)
         |> assign(:representation, Representation.of(res, profile))
         |> assign(:agent_page, agent_page(res, principal, profile))
         |> pictured()}
    end
  end

  def handle_event("write-it", _params, socket), do: {:noreply, assign(socket, :writing, true)}

  def handle_event("leave-writing", _params, socket),
    do: {:noreply, assign(socket, :writing, false)}

  # Keeps an authored account (§8.4 band 7), attributed to the principal who wrote it
  # (spec-02 §4.1) and visible to the household (spec-02 §10).
  def handle_event("write", %{"text" => text}, socket) do
    %{principal_id: principal, res: res, profile: profile} = socket.assigns

    case String.trim(text) do
      "" ->
        {:noreply, put_flash(socket, :error, "There is nothing written to keep.")}

      text ->
        {:ok, _annotation} =
          Annotations.annotate(%{
            target_id: res.id,
            body_type: AgentPage.history(),
            body: %{"text" => text},
            principal_id: principal
          })

        {:noreply,
         socket
         |> assign(writing: false, announcement: "Kept what you wrote.")
         |> assign(:agent_page, agent_page(res, principal, profile))
         |> pictured()}
    end
  end

  defp found_tracks(socket, typed) do
    %{same_track: same, profile: profile} = socket.assigns
    found = String.trim(typed)
    {offers, total} = TrackPairs.offers(same.this, Enum.map(same.own, & &1.id), found, profile)
    said = TrackPairs.found_said(found, offers, total)

    socket
    |> assign(:same_track, %{
      same
      | typed: typed,
        found: found,
        offers: offers,
        said: said,
        total: total
    })
    |> assign(:announcement, said)
  end

  # When the decision leaves this song in the recycle bin, the person is taken to the
  # surviving song with the decision as a flash. Otherwise the page is drawn again with the
  # decision shown on it.
  defp after_deciding(socket, notice) do
    case Lifecycle.state(socket.assigns.res.id) do
      {:live, _res} ->
        {:noreply, socket |> shown() |> assign(decided: notice, announcement: notice.said)}

      {:recycled, _res, _recycling} ->
        %{at: at} = notice
        {:noreply, socket |> put_flash(:info, notice.said) |> push_navigate(to: at)}
    end
  end

  defp song_played(%{assigns: %{device_id: nil}} = socket, _act, _said) do
    {:noreply,
     put_flash(
       socket,
       :error,
       "This browser holds no enrolment, so there is nowhere to record what it plays."
     )}
  end

  defp song_played(socket, act, said) do
    %{principal_id: principal, device_id: device, profile: profile, res: res} = socket.assigns

    :ok = act.(principal, device, res.id, profile)
    :ok = TransportLive.announce(principal)

    {:noreply, assign(socket, :announcement, said)}
  end

  defp play_all(%{assigns: %{device_id: nil}} = socket, _order) do
    {:noreply,
     put_flash(
       socket,
       :error,
       "This browser holds no enrolment, so there is nowhere to record what it plays."
     )}
  end

  defp play_all(socket, order) do
    %{principal_id: principal, device_id: device, profile: profile, agent_page: page} =
      socket.assigns

    :ok = Playback.play_all(principal, device, AgentPage.playable(page), order, profile)
    :ok = TransportLive.announce(principal)

    {:noreply,
     socket
     |> assign(:agent_page, agent_page(socket.assigns.res, principal, profile))
     |> pictured()
     |> assign(:announcement, if(order == :shuffled, do: "Shuffled.", else: "Playing."))}
  end

  # Members of a work that gathers others (§8.4 band 5). Returns none when the registry gives
  # the work's category no member word; otherwise reads them.
  defp members(%Res{kind: :work} = res, principal_id, profile) do
    case members_word(res) do
      nil -> []
      _word -> Serials.members(res.id, principal_id, profile)
    end
  end

  defp members(_another_kind, _principal_id, _profile), do: []

  defp members_word(res) do
    case category(res) do
      nil -> nil
      category -> Surfaces.category_icon(category).members
    end
  end

  defp category(%Res{kind: :work} = res), do: Catalog.category_of(res.id, Place.category_scheme())
  defp category(_another_kind), do: nil

  defp held_of(members, word),
    do: "#{Enum.count(members, & &1.held?)} of #{length(members)} #{word} held"

  # The member a work that gathers others (§8.4 band 2) carries on with: the first held member
  # in the arrangement that this principal has a position in (§13.3), else the first held
  # member. Nil when there are no members.
  defp carry_on([]), do: nil

  defp carry_on(members) do
    held = Enum.filter(members, & &1.held?)

    Enum.find(held, &(&1.resumed_ms != nil)) || List.first(held)
  end

  defp carried(%{resumed_ms: nil, name: name}), do: "Start with #{Words.isolated(name)}"
  defp carried(%{name: name}), do: "Carry on with #{Words.isolated(name)}"

  defp selected!(kind, params) do
    case DeepLink.read(kind, params) do
      :none ->
        nil

      {:ok, selector} ->
        selector

      {:error, reason} ->
        raise BadRequestError, message: "the deep link's selector is refused: #{inspect(reason)}"
    end
  end

  defp held!(id, kind) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:live, %Res{kind: ^kind} = res} <- Lifecycle.state(uuid) do
      res
    else
      :error ->
        raise NotFoundError, message: "#{id} is not an identifier"

      {:recycled, _res, recycling} ->
        raise GoneError, message: "this is in the recycle bin until #{recycling.purge_after}"

      {:purged, _res, _tombstone} ->
        raise GoneError, message: "this was purged, and the identifier will not be reused"

      _absent_or_another_kind ->
        raise NotFoundError, message: "nothing of this kind is held at #{id}"
    end
  end

  defp address(kind, res, selector) do
    fields =
      Map.new(Map.delete(selector, :selector_type), fn {key, value} -> {to_string(key), value} end)

    Map.merge(fields, %{
      "type" => to_string(selector.selector_type),
      "link" => "/#{Native.paths()[kind]}/#{res.id}?#{DeepLink.query(selector)}"
    })
  end

  # The unit a selector's region is measured in, as `Pluteus.Catalog.Address` names it. Spatial,
  # text-quote and track selectors have none.
  defp unit(selector), do: Address.unit(struct(Address, selector))

  # The region's mark on the medium (§10.2): a span for temporal and spatiotemporal addresses
  # with a positive extent, a box for spatial and spatiotemporal ones. Other addresses get no
  # mark.
  defp mark(nil, _extent), do: %{}

  defp mark(address, extent) do
    %{} |> span(address, extent) |> box(address)
  end

  defp span(mark, %{"type" => type} = address, %{magnitude: magnitude})
       when type in ~w(temporal spatiotemporal) and magnitude > 0 do
    Map.put(mark, :span, %{
      from: address["start_ms"] / magnitude,
      to: (address["end_ms"] || address["start_ms"]) / magnitude
    })
  end

  defp span(mark, _address, _extent), do: mark

  defp box(mark, %{"type" => type} = address) when type in ~w(spatial spatiotemporal) do
    Map.put(mark, :box, %{
      x: address["x_percent"],
      y: address["y_percent"],
      width: address["width_percent"],
      height: address["height_percent"]
    })
  end

  defp box(mark, _address), do: mark

  # The primary action and count of alternatives (§8.4 band 2), resolved per §8.1. Only a work
  # has one; every other kind returns nil.
  defp action(%Res{kind: :work, id: id}, principal_id, profile),
    do: Selection.for_principal(id, principal_id, profile)

  defp action(%Res{}, _principal_id, _profile), do: nil

  # The surface §12.1 presents this holding on, at the path §10.1 gives it. Nil for a work
  # with no category, and for a category whose surface is this page.
  defp surface_at(%Res{kind: :work, id: id}) do
    case Catalog.category_of(id, Place.category_scheme()) do
      nil -> nil
      category -> Surfaces.surface_of(category)
    end
  end

  defp surface_at(%Res{}), do: nil

  # The path of a work's surface, for each segment the registry addresses.
  defp surface_path(id, "play"), do: ~p"/works/#{id}/play"
  defp surface_path(id, "read"), do: ~p"/works/#{id}/read"
  defp surface_path(id, "view"), do: ~p"/works/#{id}/view"

  # The annotations on a res (§8.4 band 7): authored ones, attributed, and derived ones,
  # labelled with the tool and version that made them (spec-02 §4.1, §4.2). Only current
  # annotations are included.
  defp annotations(res, profile) do
    {authored, derived} = Enum.split_with(Annotations.current_on(res.id), & &1.principal_id)

    %{authored: attributed(authored, profile), derived: labelled(derived)}
  end

  # Pairs each authored annotation with its author's name, resolved under the profile
  # (spec-02 §10). An author with no person has a nil name.
  defp attributed([], _profile), do: []

  defp attributed(annotations, profile) do
    people =
      Repo.all(
        from p in Principal,
          where: p.id in ^Enum.map(annotations, & &1.principal_id),
          select: {p.id, p.person_id}
      )

    resolved =
      people
      |> Enum.map(&elem(&1, 1))
      |> Enum.reject(&is_nil/1)
      |> Resolution.resolve_many(profile)

    named = Map.new(people, fn {id, person} -> {id, person && resolved[person]} end)

    for annotation <- Enum.sort_by(annotations, & &1.id) do
      %{annotation: annotation, by: named[annotation.principal_id]}
    end
  end

  defp labelled([]), do: []

  defp labelled(annotations) do
    versions =
      Repo.all(
        from d in Derivation,
          join: v in assoc(d, :tool_version),
          where: d.id in ^Enum.map(annotations, & &1.derivation_id),
          select: {d.id, {v.tool, v.version, d.derived_at}}
      )
      |> Map.new()

    for annotation <- Enum.sort_by(annotations, & &1.id) do
      {tool, version, at} = Map.fetch!(versions, annotation.derivation_id)

      %{annotation: annotation, tool: tool, version: version, at: at}
    end
  end

  # The medium a subject has (§8.4 band 3), read from the presentation artefacts it holds.
  # Nothing is generated for a subject with no artefact.
  defp medium(res) do
    artefacts = Map.new(Presentation.for_subject(res.id), &{&1.profile, &1})

    %{
      picture: picture(artefacts),
      waveform: artefacts[Registry.waveform_overview()["name"]],
      path: "/#{Native.paths()[res.kind]}/#{res.id}/presentation"
    }
  end

  # The graded widths when any were derived, else the key frame.
  defp picture(artefacts) do
    graded =
      Registry.image_profiles()
      |> Enum.map(&artefacts[&1["name"]])
      |> Enum.reject(&is_nil/1)

    case graded do
      [] -> List.wrap(artefacts[Registry.key_frame()["name"]])
      widths -> widths
    end
  end

  # The res's extent in the given unit (§10.3). Nil when there is no unit.
  defp extent(_res, nil), do: nil

  defp extent(res, unit), do: Addressing.get_extent(res.id, unit)

  # Each related res is linked at its URI (spec-01 §9) and named under the name a person knows
  # it by. The kinds are read in one query, the names in one resolution pass, and a res that
  # pass returns nothing displayable for takes its composed name. A kind with no interface
  # page is still linked (§9.1).
  defp addresses(representation, profile) do
    related =
      for {_relation, %{"state" => "held", "value" => value}} <- representation["related"],
          id <- List.wrap(value),
          do: identifier(id)

    ids = Enum.uniq(related ++ credited(representation))

    res = Repo.all(from r in Res, where: r.id in ^ids)
    paths = Native.paths()
    resolved = Resolution.visible_many(ids, profile)
    composed = ComposedName.for_many(Enum.reject(res, &resolved[&1.id]), profile)

    Map.new(res, fn %Res{id: id, kind: kind} ->
      {id,
       %{
         at: "/#{Map.fetch!(paths, kind)}/#{id}",
         page?: Native.negotiates?(kind),
         name: named(resolved[id], composed[id], profile)
       }}
    end)
  end

  # The agents a work's credits in force name, which its Facts link to.
  defp credited(%{"own" => %{"credits" => %{"state" => "held", "value" => credits}}}),
    do: Enum.map(credits, & &1.agent_id)

  defp credited(_representation), do: []

  # A res with no displayable name is named by its composed name (§5.3, §6.3).
  defp named(nil, composed, _profile) when is_binary(composed), do: composed

  defp named(nomens, _composed, profile) when is_list(nomens),
    do: Resolution.choose(nomens, profile).nomen_string

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      principal_name={@principal_name}
      contexts={@contexts}
      findings={@findings}
      announcement={@announcement}
      socket={@socket}
      transport={@transport}
    >
      <Layouts.flash_group :if={@agent_page} flash={@flash} />
      <Agent.page
        :if={@agent_page}
        name={name(@representation)}
        page={@agent_page}
        pictures={@holding_pictures}
        order={@order}
        naming={@naming}
        named={@named}
        writing={@writing}
        same_agent={@same_agent}
        decisions={@agent_decisions}
        deciding={@deciding}
        cards={@cards}
        decided={@decided}
        principal_name={@principal_name}
      />

      <Layouts.flash_group :if={@song_page} flash={@flash} />
      <Song.page
        :if={@song_page}
        page={@song_page}
        versions_open={@versions_open}
        kinds_open={@kinds_open}
        tie_dismissed={@tie_dismissed}
        deciding={@deciding}
        cards={@cards}
        decided={@decided}
        principal_name={@principal_name}
        same_track={@same_track}
      />

      <div
        :if={!@agent_page and !@song_page}
        id="entity"
        class="mx-auto max-w-measure px-4 py-10 sm:px-6"
      >
        <Layouts.flash_group flash={@flash} />

        <%!-- Band 1 (§8.4): the category's glyph and word where it has one, and for a work that
              gathers others the count of members held. --%>
        <header class="mb-10">
          <p :if={!@category} class="text-body-sm text-on-surface-muted">{@noun}</p>
          <p
            :if={@category}
            id="entity-kind"
            class="flex flex-wrap items-center gap-x-1 text-body-sm text-on-surface-muted"
          >
            <Medium.kind category={@category} />
            <span :if={@members != []}>· {held_of(@members, @members_word)}</span>
          </p>
          <h1 id="entity-name" dir="auto" class="text-title-lg font-medium text-on-surface-strong">
            {name(@representation)}
          </h1>
          <p
            :if={composed?(@representation)}
            id="entity-name-composed"
            class="mt-1 text-body-sm text-on-surface-muted"
          >
            {Members.composed()}
          </p>
        </header>

        <section
          :if={@action}
          id="entity-action"
          aria-labelledby="entity-action-heading"
          class="mb-10"
        >
          <h2 id="entity-action-heading" class="sr-only">What you can do with this</h2>

          <div class="flex flex-wrap items-center gap-3">
            <.button
              :if={@surface_at}
              id="entity-primary-action"
              navigate={surface_path(@res.id, @surface_at)}
              variant="strong"
            >
              {verb(@noun)}
            </.button>

            <.button
              :if={!@surface_at and @carry_on}
              id="entity-primary-action"
              navigate={Members.path(@carry_on)}
              variant="strong"
            >
              {carried(@carry_on)}
            </.button>

            <.button
              :if={!@surface_at and !@carry_on}
              id="entity-primary-action"
              type="button"
              disabled
              aria-describedby="entity-action-why"
              variant="strong"
            >
              {verb(@noun)}
            </.button>

            <a
              :if={@action.alternatives > 0}
              id="entity-alternatives"
              href="#entity-band-5"
              class="underline text-body-sm"
            >
              {@action.alternatives} other {plural("version", @action.alternatives)}
            </a>
          </div>

          <p
            :if={!@surface_at and !@carry_on}
            id="entity-action-why"
            class="mt-2 text-body-sm text-on-surface-muted"
          >
            {why(@action)}
          </p>

          <p
            :if={@action.by == :nearest and @action.alternatives > 0}
            class="mt-1 text-body-sm text-on-surface-muted"
          >
            This is the version nearest what the work itself is, rather than one you asked for.
          </p>

          <p :if={@action.by == :tied} class="mt-1 text-body-sm text-on-surface-muted">
            {length(@action.tied)} of these versions can't be told apart, so the first plays.
          </p>
        </section>

        <section
          :if={@medium.picture != [] or @medium.waveform}
          id="entity-medium"
          aria-labelledby="entity-medium-heading"
          class="mb-10"
        >
          <h2 id="entity-medium-heading" class="sr-only">The thing itself</h2>

          <div :if={@medium.picture != []} class="relative">
            <img
              id="entity-picture"
              src={served(@medium, List.last(@medium.picture))}
              srcset={srcset(@medium)}
              sizes="(min-width: 48rem) 42rem, 100vw"
              width={List.last(@medium.picture).width}
              height={List.last(@medium.picture).height}
              alt=""
              class="w-full rounded-md bg-surface-raised"
            />
            <div
              :if={@mark[:box]}
              id="entity-region-outline"
              aria-hidden="true"
              class="absolute rounded-sm border-[length:var(--sys-border-width-component)] border-border-strong outline outline-offset-[-3px] outline-[color:var(--sys-color-surface-base)]"
              style={outline(@mark[:box])}
            >
            </div>
          </div>

          <canvas
            :if={@medium.waveform}
            id="entity-waveform"
            phx-hook="Waveform"
            data-src={served(@medium, @medium.waveform)}
            data-from={@mark[:span] && @mark[:span].from}
            data-to={@mark[:span] && @mark[:span].to}
            height="96"
            class="mt-4 w-full rounded-md bg-surface-raised text-on-surface-strong"
            aria-label="The loudness of this recording over its length"
          >
          </canvas>
        </section>

        <section
          :if={@address}
          id="entity-region"
          aria-labelledby="entity-region-heading"
          class="mb-10 rounded-md border-[length:var(--sys-border-width-component)] border-border-strong bg-surface-raised p-4"
        >
          <h2
            id="entity-region-heading"
            class="mb-1 text-title-md font-medium text-on-surface-strong"
          >
            What this link points at
          </h2>
          <p :if={@placed?} class="text-body-md text-on-surface-strong">{said_region(@address)}</p>
          <p :if={!@placed?} class="text-body-md text-on-surface-strong">
            This link points at {said_region(@address)}, which cannot be shown: how much of this
            there is has never been recorded, so the region cannot be placed within it.
          </p>
          <.link
            id="entity-whole"
            navigate={@whole}
            class="mt-3 inline-block underline text-body-sm"
          >
            Leave the region and see the whole
          </.link>
        </section>

        <section :if={facts(@representation) != []} aria-labelledby="entity-facts" class="mb-10">
          <h2 id="entity-facts" class="mb-2 text-title-md font-medium text-on-surface-strong">
            Facts
          </h2>
          <dl class="divide-y divide-border-subtle">
            <div :for={{name, field} <- facts(@representation)} class="flex gap-4 py-2">
              <dt class="w-48 shrink-0 text-body-sm text-on-surface-muted">{name}</dt>
              <dd class="text-body-sm text-on-surface-strong">
                <.credits :if={name == "credits"} field={field} addresses={@addresses} />
                <.value :if={name != "credits"} field={field} />
              </dd>
            </div>
          </dl>
        </section>

        <Members.band
          :if={@members_word}
          members={@members}
          pictures={@member_pictures}
          word={@members_word}
          principal_name={@principal_name}
        />

        <.band
          :for={{band, heading} <- [{5, "Structure"}, {6, "Connections"}]}
          id={"entity-band-#{band}"}
          heading={heading}
          rows={in_band(@representation, band)}
          addresses={@addresses}
        />

        <section
          :if={@annotations.authored != [] or @annotations.derived != []}
          id="entity-annotations"
          aria-labelledby="entity-annotations-heading"
          class="mb-10"
        >
          <h2
            id="entity-annotations-heading"
            class="mb-2 text-title-md font-medium text-on-surface-strong"
          >
            What has been said about this
          </h2>

          <ul class="divide-y divide-border-subtle">
            <li :for={%{annotation: annotation, by: by} <- @annotations.authored} class="py-3">
              <p dir="auto" class="text-body-sm text-on-surface-strong">{said(annotation.body)}</p>
              <p class="text-caption text-on-surface-muted">
                {annotation.body_type} · {attribution(by)}
              </p>
            </li>

            <li
              :for={%{annotation: annotation, tool: tool, version: version} <- @annotations.derived}
              class="py-3"
            >
              <p class="text-body-sm text-on-surface-strong">{said(annotation.body)}</p>
              <p class="text-caption text-on-surface-muted">
                {annotation.body_type} · {tool} {version}
              </p>
            </li>
          </ul>
        </section>
      </div>
    </Chrome.shell>
    """
  end

  attr :id, :string, required: true
  attr :heading, :string, required: true
  attr :rows, :list, required: true
  attr :addresses, :map, required: true

  defp band(assigns) do
    ~H"""
    <section :if={@rows != []} aria-labelledby={@id} class="mb-10">
      <h2 id={@id} class="mb-2 text-title-md font-medium text-on-surface-strong">{@heading}</h2>
      <dl class="divide-y divide-border-subtle">
        <div :for={{label, field} <- @rows} class="flex gap-4 py-2">
          <dt class="w-48 shrink-0 text-body-sm text-on-surface-muted">{label}</dt>
          <dd class="text-body-sm text-on-surface-strong">
            <.links
              :if={field["state"] == "held"}
              ids={List.wrap(field["value"])}
              addresses={@addresses}
            />
            <Absence.statement :if={field["state"] != "held"} state={field["state"]} />
          </dd>
        </div>
      </dl>
    </section>
    """
  end

  attr :ids, :list, required: true
  attr :addresses, :map, required: true
  attr :shown, :integer, default: @shown

  # Each related res is named by the name a person knows it by and linked at its own URI
  # (spec-07 §4.1, §3.3). Each line is described by what distinguishes it (§8.2). Element ids
  # are the identifier, stable across a patch (§17.7).
  defp links(assigns) do
    assigns = assign(assigns, :all, length(assigns.ids))

    ~H"""
    <ul class="flex flex-col gap-1">
      <li :for={id <- @ids |> Enum.take(@shown) |> Enum.map(&identifier/1)}>
        <.related id={id} address={Map.fetch!(@addresses, id)} />
      </li>

      <%!-- Links beyond @shown are counted, not listed (§9.4). --%>
      <li :if={@all > @shown} class="text-body-sm text-on-surface-muted">
        and {@all - @shown} more
      </li>
    </ul>
    """
  end

  # A kind with a page in this live session is linked for in-session navigation (§9.1). A kind
  # that answers only the representation is linked as a plain anchor.
  attr :id, :string, required: true
  attr :address, :map, required: true

  defp related(%{address: %{page?: true}} = assigns) do
    ~H"""
    <.link id={"entity-link-#{@id}"} navigate={@address.at} dir="auto" class="underline">
      {@address.name}
    </.link>
    """
  end

  defp related(assigns) do
    ~H"""
    <a id={"entity-link-#{@id}"} href={@address.at} dir="auto" class="underline">
      {@address.name}
    </a>
    """
  end

  attr :field, :map, required: true

  defp value(assigns) do
    ~H"""
    <Absence.field field={@field}>{said(@field["value"])}</Absence.field>
    """
  end

  attr :field, :map, required: true
  attr :addresses, :map, required: true

  # A work's credits in force, one line per role (§8.5), each agent by the name it was credited
  # under and linked to its own page.
  defp credits(assigns) do
    ~H"""
    <Absence.field field={@field}>
      <span
        :for={[%{role: role} | _] = credits <- Enum.chunk_by(@field["value"], & &1.role)}
        class="block"
      >
        {Listening.in_role(role)}
        <span :for={{credit, index} <- Enum.with_index(credits)}>
          {if index > 0, do: ", "}<.link
            id={"credit-#{role}-#{credit.agent_id}"}
            navigate={Map.fetch!(@addresses, credit.agent_id).at}
            dir="auto"
            class="underline"
          >{credit.name}</.link>
        </span>
      </span>
    </Absence.field>
    """
  end

  # A related field's value is an identifier, or a map carrying one and its position.
  defp identifier(%{"id" => id}), do: id
  defp identifier(id) when is_binary(id), do: id

  defp said(value) when is_binary(value), do: value
  defp said(value) when is_number(value), do: to_string(value)
  defp said(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp said(value) when is_atom(value), do: to_string(value)
  defp said(value) when is_list(value), do: Enum.map_join(value, ", ", &said/1)
  defp said(%{} = value), do: Enum.map_join(value, ", ", fn {k, v} -> "#{k}: #{said(v)}" end)

  defp name(representation) do
    case representation["name"] do
      %{"state" => "held", "value" => value} -> value
      _absent -> representation["composed_name"] || Absence.words(representation["name"]["state"])
    end
  end

  defp composed?(representation) do
    representation["name"]["state"] != "held" and not is_nil(representation["composed_name"])
  end

  # The author's name, or the statement that the author has no person of its own (§17.3).
  defp attribution(nil), do: "by a principal with no person of its own"
  defp attribution(nomen), do: "by #{Words.isolated(nomen.nomen_string)}"

  # The reason a disabled action control gives (§17.3), for a holding with no surface to reach.
  defp why(%{digital_item: nil}),
    do: "No file is held for this."

  defp why(%{}), do: "No kind is recorded for this."

  # The verb for the noun band 1 said (§8.5).
  defp verb(noun) when noun in ~w(recording album film episode), do: "Play"
  defp verb(_noun), do: "Open"

  defp plural(word, 1), do: word
  defp plural(word, _many), do: word <> "s"

  # The artefact's URI under its subject, by profile name (§11.1).
  defp served(medium, artefact), do: "#{medium.path}/#{artefact.profile}"

  # Places the outline from the spatial region's percentages of the picture. The outline's
  # inner edge uses the base surface tone.
  defp outline(%{x: x, y: y, width: width, height: height}) do
    "left: #{x}%; top: #{y}%; width: #{width}%; height: #{height}%"
  end

  # Each graded artefact at its width, for the browser to choose from by CSS pixels times
  # device pixel ratio.
  defp srcset(medium) do
    Enum.map_join(medium.picture, ", ", &"#{served(medium, &1)} #{&1.width}w")
  end

  @doc """
  The region a deep link names, in words (§10.2). Raises for a type with no words.
  """
  @spec said_region(map()) :: String.t()
  def said_region(%{"type" => "temporal"} = address), do: span(address)

  def said_region(%{"type" => "spatiotemporal"} = address),
    do: "#{span(address)}, in part of the picture"

  def said_region(%{"type" => "spatial"}), do: "part of the picture"
  def said_region(%{"type" => "page"} = address), do: "page #{address["page_number"]}"

  def said_region(%{"type" => "text_position"} = address),
    do: "#{address["text_unit"]}s #{address["start_offset"]} to #{address["end_offset"]}"

  def said_region(%{"type" => "text_quote"} = address),
    do: "the passage beginning “#{Words.isolated(address["quote_exact"])}”"

  def said_region(%{"type" => "track"} = address),
    do: "the #{address["stream_language"]} #{address["stream_kind"]} track"

  defp span(address) do
    case address["end_ms"] do
      nil -> "#{clock(address["start_ms"])}"
      end_ms -> "#{clock(address["start_ms"])} to #{clock(end_ms)}"
    end
  end

  defp clock(milliseconds) do
    seconds = milliseconds / 1000
    minutes = seconds |> trunc() |> div(60)
    rest = :erlang.float_to_binary(seconds - minutes * 60, decimals: 1)

    "#{minutes}:#{String.pad_leading(rest, 4, "0")}"
  end

  defp facts(representation) do
    representation |> Map.fetch!("own") |> Enum.sort_by(&elem(&1, 0))
  end

  defp in_band(representation, band) do
    placed = relations()

    for {relation, field} <- Map.fetch!(representation, "related"),
        {^band, label} <- [Map.fetch!(placed, relation)] do
      {label, field}
    end
    |> Enum.sort_by(&elem(&1, 0))
  end
end
