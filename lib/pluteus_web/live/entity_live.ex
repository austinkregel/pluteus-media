defmodule PluteusWeb.EntityLive do
  @moduledoc "The interface page every res with one shares."

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Agents.Page, as: AgentPage
  alias Pluteus.Annotations
  alias Pluteus.Annotations.Annotation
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
  alias Pluteus.Languages
  alias Pluteus.Lifecycle
  alias Pluteus.Music.SongPage
  alias Pluteus.Playback
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Registry
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Representation
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Representation.Field
  alias Pluteus.Representation.Registry, as: Fields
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
  alias PluteusWeb.Surfaces.Song
  alias PluteusWeb.TrackPairs
  alias PluteusWeb.TransportLive
  alias PluteusWeb.Words

  @structure %{
    "work" => "Version of",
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

  @fields %{
    "creators" => "Created by",
    "credits" => "Credits",
    "time_span" => "Date",
    "digital_items" => "Files held",
    "assets" => "Stored copies",
    "language" => "Language",
    "loudness" => "Loudness"
  }

  @units %{"lufs" => "LUFS", "dbfs" => "dBFS", "hz" => "Hz", "bpm" => "BPM", "ms" => "ms"}

  @measurements "measurements"

  @doc "Every relation the page places, with its band and the label it is said by."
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

    if connected?(socket), do: :ok = Presentation.subscribe()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_id, principal_id)
     |> assign(:principal_name, Interface.principal_name(principal_id, profile))
     |> assign(:identity, Interface.identity(principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:transport, Interface.transport(session))
     |> assign(:device_id, session["device_id"])
     |> assign(:announcement, "")}
  end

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
    action = action(res, socket.assigns.principal_id, profile)
    category = category(res)
    carry_on = carry_on(members)

    {:noreply,
     socket
     |> assign(:res, res)
     |> assign(:representation, representation)
     |> assign(:annotations, annotations(res, profile))
     |> assign(:action, action)
     |> assign(:why, why(action, members, members_word(res), category))
     |> assign(:surface_at, surface_at(res))
     |> assign(:noun, ComposedName.noun(res.kind))
     |> assign(:category, category)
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
     |> assign(:extras, extras(res, socket.assigns.principal_id, profile))
     |> assign(:extra_of, extra_of(res, profile))
     |> assign(:members_word, members_word(res))
     |> assign(:member_word, member_word(res))
     |> assign(:carry_on, carry_on)
     |> assign(:season, season(members, carry_on))
     |> assign(:address, address)
     |> assign(:placed?, is_nil(unit) or not is_nil(extent))
     |> assign(:mark, mark(address, extent))
     |> assign(:kind, kind)
     |> assign(:whole, "/#{Native.paths()[kind]}/#{res.id}")
     |> pictured()}
  end

  defp pictured(socket) do
    %{agent_page: page, members: members, extras: extras} = socket.assigns

    holdings =
      if page, do: for(%{holdings: held} <- page.groups, h <- held, do: {h.id, h.cover}), else: []

    moving = for %{held?: true, manifestation_id: id} <- members ++ extras, do: {id, id}

    socket
    |> assign(:holding_pictures, Pictures.of(holdings, "image-320"))
    |> assign(:member_pictures, Pictures.of(moving, Map.fetch!(Registry.key_frame(), "name")))
  end

  @impl Phoenix.LiveView
  def handle_info({:presentation, subject}, socket) do
    %{holding_pictures: holdings, member_pictures: members} = socket.assigns

    if MapSet.member?(Pictures.subjects(holdings), subject) or
         MapSet.member?(Pictures.subjects(members), subject),
       do: {:noreply, pictured(socket)},
       else: {:noreply, socket}
  end

  defp kind!(uri) do
    segments = uri |> URI.parse() |> Map.fetch!(:path) |> String.split("/", trim: true)

    Native.kind_at(segments) ||
      raise NotFoundError, message: "nothing of any kind is addressed at #{uri}"
  end

  @agents [:artist, :person, :collective_agent]

  @shown 12

  defp agent_page(%Res{kind: kind} = res, principal_id, profile) when kind in @agents,
    do: AgentPage.of(res, principal_id, profile)

  defp agent_page(_another_kind, _principal_id, _profile), do: nil

  defp agent_decisions(%Res{kind: kind, id: id}, profile) when kind in @agents do
    for candidate <- AgentPairs.decided_on(id) do
      card = Pairs.card(candidate, profile)
      Map.put(card, :said, AgentPairs.decision_said(card, id, profile))
    end
  end

  defp agent_decisions(_another_kind, _profile), do: []

  defp shown(%{assigns: %{song_page: page}} = socket) when not is_nil(page),
    do: song_shown(socket)

  defp shown(socket) do
    %{res: res, principal_id: principal, profile: profile} = socket.assigns

    socket
    |> assign(:agent_page, agent_page(res, principal, profile))
    |> assign(:agent_decisions, agent_decisions(res, profile))
    |> pictured()
  end

  defp shown_pair!(socket, id) do
    %{song_page: page, agent_decisions: decisions} = socket.assigns
    also = if page, do: Enum.map(page.also, & &1.candidate), else: []
    decided = Enum.map(decisions, & &1.candidate)

    Enum.find(also ++ decided, &(&1.id == id)) ||
      raise ArgumentError, "#{id} is not a decision this page shows"
  end

  defp song_page(%Res{kind: :work, id: id}, principal_id, profile) do
    if SongPage.drawn?(id), do: SongPage.of(id, principal_id, profile)
  end

  defp song_page(_another_kind, _principal_id, _profile), do: nil

  defp song_shown(socket) do
    %{res: res, principal_id: principal, profile: profile} = socket.assigns

    assign(socket, :song_page, SongPage.of(res.id, principal, profile))
  end

  @impl Phoenix.LiveView
  def handle_event("song-play", _params, socket),
    do: song_played(socket, &Playback.play/4, "Playing.")

  def handle_event("song-queue", _params, socket),
    do: song_played(socket, &Playback.enqueue/4, "Queued.")

  def handle_event("song-versions", _params, socket),
    do: {:noreply, update(socket, :versions_open, &(not &1))}

  def handle_event("song-choose", %{"expression" => expression}, socket) do
    %{song_page: page, principal_id: principal} = socket.assigns

    unless Enum.any?(page.versions, &(&1.expression_id == expression and &1.places != [])) do
      raise ArgumentError, "#{expression} is not a recording this page offered"
    end

    {:ok, _chosen} = Selection.choose(principal, page.work_id, expression)

    {:noreply, socket |> song_shown() |> assign(:announcement, "Chosen.")}
  end

  def handle_event("song-tie-yes", _params, socket) do
    %{song_page: page, principal_id: principal} = socket.assigns
    {:ok, _chosen} = Selection.choose(principal, page.work_id, page.selection.expression.id)

    {:noreply, socket |> song_shown() |> assign(:announcement, "Chosen.")}
  end

  def handle_event("song-tie-another", _params, socket),
    do: {:noreply, assign(socket, versions_open: true, tie_dismissed: true)}

  def handle_event("song-tie-unknown", _params, socket),
    do: {:noreply, assign(socket, :tie_dismissed, true)}

  def handle_event("song-say-kind", _params, socket),
    do: {:noreply, update(socket, :kinds_open, &(not &1))}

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
        do: "Kind of recording: #{Surfaces.recording_kind(value).name}",
        else: "Kind of recording: #{Surfaces.unsaid_kind()}"

    {:noreply, socket |> song_shown() |> assign(kinds_open: false, announcement: said)}
  end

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
        {:noreply, socket |> shown() |> put_flash(:error, "Already decided by someone else")}

      {:error, {:stands, said}} ->
        {:noreply, put_flash(socket, :error, said)}
    end
  end

  def handle_event("same-agent", _params, socket) do
    same =
      if socket.assigns.same_agent,
        do: nil,
        else: %{typed: "", found: "", offers: [], said: ""}

    {:noreply, assign(socket, :same_agent, same)}
  end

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
        {:noreply, put_flash(socket, :error, "Already decided not the same")}
    end
  end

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

      {:error, {:already_decided, _decision}} ->
        {:noreply,
         socket
         |> found_tracks(socket.assigns.same_track.typed)
         |> put_flash(:error, "Already decided by someone else")}
    end
  end

  def handle_event("season", %{"season" => season}, socket) do
    seasons = for {key, _in_it} <- Members.seasons(socket.assigns.members), do: key

    unless season in seasons do
      raise ArgumentError, "#{inspect(season)} is not a season this page lists"
    end

    {:noreply, assign(socket, :season, season)}
  end

  def handle_event("agent-play", _params, socket), do: play_all(socket, :in_order)
  def handle_event("agent-shuffle", _params, socket), do: play_all(socket, :shuffled)

  def handle_event("agent-order", _params, socket) do
    order = if socket.assigns.order == :oldest, do: :newest, else: :oldest

    {:noreply, assign(socket, :order, order)}
  end

  def handle_event("name-it", _params, socket),
    do: {:noreply, assign(socket, naming: true, named: nil)}

  def handle_event("leave-name", _params, socket), do: {:noreply, assign(socket, :naming, false)}

  def handle_event("rename", %{"name" => name}, socket) do
    %{principal_id: principal, res: res, profile: profile} = socket.assigns

    case String.trim(name) do
      "" ->
        {:noreply, put_flash(socket, :error, "Empty name")}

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

  def handle_event("write", %{"text" => text}, socket) do
    %{principal_id: principal, res: res, profile: profile} = socket.assigns

    case String.trim(text) do
      "" ->
        {:noreply, put_flash(socket, :error, "Nothing written")}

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
         |> assign(writing: false, announcement: "Kept.")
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

  defp after_deciding(socket, notice) do
    case Lifecycle.state(socket.assigns.res.id) do
      {:live, _res} ->
        {:noreply, socket |> shown() |> assign(decided: notice, announcement: notice.said)}

      {:recycled, _res, _recycling} ->
        %{at: at} = notice
        {:noreply, socket |> put_flash(:info, notice.said) |> push_navigate(to: at)}
    end
  end

  defp song_played(%{assigns: %{device_id: nil}} = socket, _act, _said),
    do: {:noreply, put_flash(socket, :error, "Not enrolled")}

  defp song_played(socket, act, said) do
    %{principal_id: principal, device_id: device, profile: profile, res: res} = socket.assigns

    :ok = act.(principal, device, res.id, profile)
    :ok = TransportLive.announce(principal)

    {:noreply, assign(socket, :announcement, said)}
  end

  defp play_all(%{assigns: %{device_id: nil}} = socket, _order),
    do: {:noreply, put_flash(socket, :error, "Not enrolled")}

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

  defp members(%Res{kind: :work} = res, principal_id, profile) do
    case members_word(res) do
      nil -> []
      _word -> Serials.members(res.id, principal_id, profile)
    end
  end

  defp members(_another_kind, _principal_id, _profile), do: []

  defp extras(%Res{kind: :work, id: id}, principal_id, profile),
    do: Serials.extras(id, principal_id, profile)

  defp extras(_another_kind, _principal_id, _profile), do: []

  defp extra_of(%Res{kind: :work, id: id}, profile) do
    if main = Serials.extra_of(id),
      do: %{id: main, name: name(Representation.of(Repo.get!(Res, main), profile))}
  end

  defp extra_of(_another_kind, _profile), do: nil

  defp members_word(res) do
    case category(res) do
      nil -> nil
      category -> Surfaces.category_icon(category).members
    end
  end

  defp member_word(res) do
    case category(res) do
      nil -> nil
      category -> Surfaces.category_icon(category).member
    end
  end

  defp category(%Res{kind: :work} = res), do: Catalog.category_of(res.id, Place.category_scheme())
  defp category(_another_kind), do: nil

  defp held_of(members, one, word) do
    case {Enum.count(members, & &1.held?), length(members)} do
      {1, 1} -> "1 #{one}, held"
      {all, all} -> "#{all} #{word}, all held"
      {held, all} -> "#{held} of #{all} #{word} held"
    end
  end

  defp seasons_of(members) do
    case members |> Enum.map(& &1.season) |> Enum.filter(&is_integer/1) |> Enum.uniq() do
      [] -> nil
      [_one] -> "1 season"
      seasons -> "#{length(seasons)} seasons"
    end
  end

  defp watched_of(members) do
    held = Enum.filter(members, & &1.held?)

    %{watched: Enum.count(held, & &1.watched?), of: length(held), word: finished_word(held)}
  end

  defp finished_word([]), do: nil

  defp finished_word([first | _rest]),
    do: first.category |> Members.finished() |> String.downcase()

  defp said_of(members, one, word) do
    [seasons_of(members), held_of(members, one, word), lasted_of_held(members)]
    |> Enum.reject(&is_nil/1)
  end

  defp lasted_of_held(members) do
    {total, measured, _all} = Members.lasting(members)
    Members.lasted({total, measured, Enum.count(members, & &1.held?)})
  end

  defp carry_on([]), do: nil

  defp carry_on(members) do
    held = Enum.filter(members, & &1.held?)

    Enum.find(held, & &1.resumed_ms) || after_the_last_watched(held) || List.first(held)
  end

  defp after_the_last_watched(held) do
    held |> Enum.reverse() |> Enum.take_while(&(not &1.watched?)) |> List.last()
  end

  defp season([], _carry_on), do: nil
  defp season(members, nil), do: members |> Members.seasons() |> hd() |> elem(0)
  defp season(members, member), do: Members.season_of(member, members)

  defp carried(%{resumed_ms: nil} = member, one),
    do: "#{verb(member.category)} #{Members.placed(member, one)}"

  defp carried(member, one), do: "Resume #{Members.placed(member, one)}"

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
        raise GoneError, message: "this was purged"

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

  defp unit(selector), do: Address.unit(struct(Address, selector))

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

  defp action(%Res{kind: :work, id: id}, principal_id, profile),
    do: Selection.for_principal(id, principal_id, profile)

  defp action(%Res{}, _principal_id, _profile), do: nil

  defp surface_at(%Res{kind: :work, id: id}) do
    case Catalog.category_of(id, Place.category_scheme()) do
      nil -> nil
      category -> Surfaces.surface_of(category)
    end
  end

  defp surface_at(%Res{}), do: nil

  defp surface_path(id, "play"), do: ~p"/works/#{id}/play"
  defp surface_path(id, "read"), do: ~p"/works/#{id}/read"
  defp surface_path(id, "view"), do: ~p"/works/#{id}/view"

  defp annotations(res, profile) do
    {authored, derived} = Enum.split_with(Annotations.current_on(res.id), & &1.principal_id)

    %{authored: attributed(authored, profile), derived: labelled(derived)}
  end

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

  defp medium(res) do
    artefacts = Map.new(Presentation.for_subject(res.id), &{&1.profile, &1})

    %{
      picture: picture(artefacts),
      waveform: artefacts[Registry.waveform_overview()["name"]],
      path: "/#{Native.paths()[res.kind]}/#{res.id}/presentation"
    }
  end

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

  defp extent(_res, nil), do: nil

  defp extent(res, unit), do: Addressing.get_extent(res.id, unit)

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

  defp credited(%{"own" => %{"credits" => %{"state" => "held", "value" => credits}}}),
    do: Enum.map(credits, & &1.agent_id)

  defp credited(_representation), do: []

  defp named(nil, composed, _profile) when is_binary(composed), do: composed

  defp named(nomens, _composed, profile) when is_list(nomens),
    do: Resolution.choose(nomens, profile).nomen_string

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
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
        class="mx-auto flex w-full max-w-[70rem] flex-col gap-8 px-4 py-8 sm:px-8"
      >
        <Layouts.flash_group flash={@flash} />

        <header class="flex flex-wrap items-end gap-x-8 gap-y-4">
          <span
            :if={@category && @medium.picture == []}
            id="entity-poster"
            aria-hidden="true"
            class={[
              "flex w-28 shrink-0 items-center justify-center rounded-md bg-surface-raised sm:w-40",
              "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
              poster_shape(@category)
            ]}
          >
            <.icon
              name={Surfaces.category_icon(@category).glyph}
              size={80}
              class={PluteusWeb.Picture.hue(Surfaces.category_icon(@category).class)}
            />
          </span>

          <div class="flex min-w-0 grow basis-[26rem] flex-col gap-1.5">
            <p :if={!@category} class="text-body-sm text-on-surface-muted">{@noun}</p>
            <.link
              :if={@category}
              id="entity-kind"
              navigate={Chrome.kind_address(@category)}
              class="inline-flex min-h-control-height items-center gap-2 self-start text-body-sm text-on-surface-muted hover:text-on-surface-strong"
            >
              <.icon
                name={Surfaces.category_icon(@category).glyph}
                class={PluteusWeb.Picture.hue(Surfaces.category_icon(@category).class)}
              />
              {Surfaces.category_icon(@category).name}
            </.link>

            <h1
              id="entity-name"
              dir="auto"
              class="break-words text-title-lg font-semibold text-on-surface-strong"
            >
              {name(@representation)}
            </h1>

            <.link
              :if={@extra_of}
              id="entity-extra-of"
              navigate={~p"/works/#{@extra_of.id}"}
              class="inline-flex min-h-control-height items-center gap-1 self-start text-body-sm underline"
            >
              Extra of <span dir="auto">{@extra_of.name}</span>
            </.link>

            <p
              :if={@members != []}
              id="entity-said"
              class="text-body-sm text-on-surface-muted"
            >
              {Enum.join(said_of(@members, @member_word, @members_word), " · ")}
            </p>

            <div
              :if={@members != [] and watched_of(@members).watched > 0}
              id="entity-watched"
              class="mt-1 flex max-w-[22rem] items-center gap-3"
            >
              <span
                aria-hidden="true"
                class="h-1 grow overflow-hidden rounded-full bg-fill-subtle-strong"
              >
                <span
                  class="block h-1 rounded-full bg-on-surface-strong"
                  style={"width: #{Float.round(watched_of(@members).watched / watched_of(@members).of * 100, 1)}%"}
                >
                </span>
              </span>
              <span class="shrink-0 text-caption tabular-nums text-on-surface-muted">
                {watched_of(@members).watched} of {watched_of(@members).of} {watched_of(@members).word}
              </span>
            </div>

            <section
              :if={@action}
              id="entity-action"
              aria-labelledby="entity-action-heading"
              class="mt-3 flex flex-col gap-1"
            >
              <h2 id="entity-action-heading" class="sr-only">Actions</h2>

              <div class="flex flex-wrap items-center gap-x-3 gap-y-2">
                <.button
                  :if={@surface_at}
                  id="entity-primary-action"
                  navigate={surface_path(@res.id, @surface_at)}
                  variant="primary"
                >
                  <.icon :if={Surfaces.plays?(@category)} name="hero-play-mini" />
                  {verb(@category)}
                </.button>

                <.button
                  :if={!@surface_at and @carry_on}
                  id="entity-primary-action"
                  navigate={Members.path(@carry_on)}
                  variant="primary"
                >
                  <.icon :if={Surfaces.plays?(@carry_on.category)} name="hero-play-mini" />
                  {carried(@carry_on, @member_word)}
                </.button>

                <span
                  :if={(!@surface_at and @carry_on) && @carry_on.resumed_ms}
                  id="entity-reached"
                  class="text-body-sm tabular-nums text-on-surface-muted"
                >
                  {Members.reached(@carry_on)}
                </span>

                <.button
                  :if={!@surface_at and !@carry_on}
                  id="entity-primary-action"
                  type="button"
                  disabled
                  aria-describedby={@why && "entity-action-why"}
                  variant="strong"
                >
                  {verb(@category)}
                </.button>

                <a
                  :if={@action.alternatives > 0}
                  id="entity-alternatives"
                  href="#entity-band-5"
                  class="inline-flex min-h-control-height items-center underline text-body-sm"
                >
                  {@action.alternatives} other {plural("version", @action.alternatives)}
                </a>
              </div>

              <p
                :if={!@surface_at and !@carry_on and @why}
                id="entity-action-why"
                class="text-body-sm text-on-surface-muted"
              >
                {@why}
              </p>

              <p
                :if={@action.by == :nearest and @action.alternatives > 0}
                class="text-body-sm text-on-surface-muted"
              >
                Not chosen
              </p>

              <p :if={@action.by == :tied} class="text-body-sm text-on-surface-muted">
                Not chosen · {length(@action.tied)} versions · no recorded difference
              </p>
            </section>
          </div>
        </header>

        <section
          :if={@medium.picture != [] or @medium.waveform}
          id="entity-medium"
          aria-labelledby="entity-medium-heading"
          class="w-full max-w-[42rem]"
        >
          <h2 id="entity-medium-heading" class="sr-only">{medium_heading(@medium)}</h2>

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
              class="absolute rounded-sm border-[length:var(--sys-border-width-component)] border-border-strong outline outline-offset-[calc(var(--sys-border-width-component)*-2)] outline-[color:var(--sys-color-surface-base)]"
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
            aria-label="Waveform"
          >
          </canvas>
        </section>

        <section
          :if={@address}
          id="entity-region"
          aria-labelledby="entity-region-heading"
          class="w-full max-w-[42rem] rounded-md border-[length:var(--sys-border-width-component)] border-border-strong bg-surface-raised p-4"
        >
          <h2
            id="entity-region-heading"
            class="mb-1 text-body-md font-semibold text-on-surface-strong"
          >
            Linked region
          </h2>
          <p :if={@placed?} class="text-body-md text-on-surface-strong">{said_region(@address)}</p>
          <p :if={!@placed?} class="text-body-md text-on-surface-strong">
            {said_region(@address)} · not placed · length never recorded
          </p>
          <.link
            id="entity-whole"
            navigate={@whole}
            class="mt-3 inline-flex min-h-control-height items-center underline text-body-sm"
          >
            See the whole
          </.link>
        </section>

        <section
          :if={facts(@representation) != []}
          aria-labelledby="entity-facts"
          class="flex flex-col gap-3"
        >
          <h2 id="entity-facts" class="text-body-md font-semibold text-on-surface-strong">
            Details
          </h2>
          <dl class={card()}>
            <div :for={{label, name, field, unit} <- facts(@representation)} class={card_row()}>
              <dt class={card_label()}>{label}</dt>
              <dd class="min-w-0 max-w-measure text-body-sm text-on-surface-strong">
                <.credits :if={name == "credits"} field={field} addresses={@addresses} />
                <.value :if={name != "credits"} field={field} unit={unit} />
              </dd>
            </div>
          </dl>
        </section>

        <Members.band
          :if={@members_word}
          members={@members}
          pictures={@member_pictures}
          word={@members_word}
          one={@member_word}
          season={@season}
        />

        <.band
          id="entity-band-5"
          heading="Structure"
          rows={in_band(@representation, 5)}
          addresses={@addresses}
        />

        <Members.extras extras={@extras} pictures={@member_pictures} />

        <.band
          id="entity-band-6"
          heading="Connections"
          rows={in_band(@representation, 6)}
          addresses={@addresses}
        />

        <section
          :if={@annotations.authored != [] or @annotations.derived != []}
          id="entity-annotations"
          aria-labelledby="entity-annotations-heading"
          class="flex flex-col gap-3"
        >
          <h2
            id="entity-annotations-heading"
            class="text-body-md font-semibold text-on-surface-strong"
          >
            Notes
          </h2>

          <ul class={card()}>
            <li
              :for={%{annotation: annotation, by: by} <- @annotations.authored}
              class="px-4 py-3"
            >
              <p dir="auto" class="max-w-measure text-body-sm text-on-surface-strong">
                {noted(annotation)}
              </p>
              <p class="text-caption text-on-surface-muted">
                {body_type(annotation)} · {attribution(by)}
              </p>
            </li>

            <li
              :for={%{annotation: annotation, tool: tool, version: version} <- @annotations.derived}
              class="px-4 py-3"
            >
              <p class="max-w-measure text-body-sm text-on-surface-strong">{noted(annotation)}</p>
              <p class="text-caption text-on-surface-muted">
                {body_type(annotation)} · {tool} {version}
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
    <section :if={@rows != []} aria-labelledby={@id} class="flex flex-col gap-3">
      <h2 id={@id} class="text-body-md font-semibold text-on-surface-strong">{@heading}</h2>
      <dl class={card()}>
        <div :for={{label, field} <- @rows} class={card_row()}>
          <dt class={card_label()}>{label}</dt>
          <dd class="min-w-0 max-w-measure text-body-sm text-on-surface-strong">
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

  defp links(assigns) do
    assigns = assign(assigns, :all, length(assigns.ids))

    ~H"""
    <ul class="flex flex-col gap-1">
      <li :for={id <- @ids |> Enum.take(@shown) |> Enum.map(&identifier/1)}>
        <.related id={id} address={Map.fetch!(@addresses, id)} />
      </li>

      <li :if={@all > @shown} class="text-body-sm text-on-surface-muted">
        and {@all - @shown} more
      </li>
    </ul>
    """
  end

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
  attr :unit, :string, default: nil

  defp value(assigns) do
    ~H"""
    <Absence.field field={@field}>{measured(@field["value"], @unit)}</Absence.field>
    """
  end

  defp measured(value, nil), do: said(value)
  defp measured(value, unit), do: "#{said(value)} #{unit}"

  attr :field, :map, required: true
  attr :addresses, :map, required: true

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

  defp identifier(%{"id" => id}), do: id
  defp identifier(id) when is_binary(id), do: id

  defp said(value) when is_binary(value), do: value
  defp said(value) when is_number(value), do: to_string(value)
  defp said(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp said(value) when is_atom(value), do: to_string(value)
  defp said(value) when is_list(value), do: Enum.map_join(value, ", ", &said/1)

  defp unit_of(key), do: Map.fetch!(@units, key |> String.split("_") |> List.last())

  defp noted(%Annotation{body: %{"text" => text} = body}) when map_size(body) == 1, do: text

  defp noted(%Annotation{body_type: @measurements, body: body}), do: counted(map_size(body))

  defp noted(%Annotation{body_type: type, body: body}) do
    if type == Annotation.absence(),
      do: "#{Map.fetch!(@fields, body["field"])} · #{Absence.words(body["assertion"])}",
      else: as_recorded(body)
  end

  defp counted(1), do: "1 value"
  defp counted(values), do: "#{values} values"

  defp as_recorded(%{} = body),
    do: Enum.map_join(body, "; ", fn {key, value} -> "#{key}: #{as_recorded(value)}" end)

  defp as_recorded(value) when is_list(value), do: Enum.map_join(value, ", ", &as_recorded/1)
  defp as_recorded(value), do: said(value)

  defp body_type(%Annotation{body_type: @measurements}), do: "Measurements"

  defp body_type(%Annotation{body_type: type}),
    do: type |> String.replace("_", " ") |> Words.capitalized()

  defp medium_heading(%{picture: []}), do: "Waveform"
  defp medium_heading(%{waveform: nil}), do: "Picture"
  defp medium_heading(%{}), do: "Picture and waveform"

  defp name(representation) do
    case representation["name"] do
      %{"state" => "held", "value" => value} -> value
      _absent -> representation["composed_name"] || Absence.words(representation["name"]["state"])
    end
  end

  defp attribution(nil), do: "No person"
  defp attribution(nomen), do: "by #{Words.isolated(nomen.nomen_string)}"

  defp why(nil, _members, _word, _category), do: nil
  defp why(_action, [_counted | _rest], word, _category) when is_binary(word), do: nil
  defp why(_action, [], word, _category) when is_binary(word), do: "No #{word} held"
  defp why(%{digital_item: nil}, _members, nil, _category), do: "No file"
  defp why(%{}, _members, nil, nil), do: "No kind recorded"
  defp why(%{}, _members, nil, _category), do: "No player"

  defp card do
    [
      "divide-y divide-border-subtle rounded-md bg-surface-raised",
      "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]
  end

  defp card_row, do: "flex flex-wrap gap-x-4 gap-y-1 px-4 py-2.5"

  defp card_label, do: "w-40 shrink-0 text-body-sm text-on-surface-muted"

  defp poster_shape(category) do
    case Surfaces.category_icon(category).class do
      "audio" -> "aspect-square"
      upright when upright in ~w(video image text package software) -> "aspect-[2/3]"
    end
  end

  defp verb(category), do: Members.verb(category)

  defp plural(word, 1), do: word
  defp plural(word, _many), do: word <> "s"

  defp served(medium, artefact), do: "#{medium.path}/#{artefact.profile}"

  defp outline(%{x: x, y: y, width: width, height: height}) do
    "left: #{x}%; top: #{y}%; width: #{width}%; height: #{height}%"
  end

  defp srcset(medium) do
    Enum.map_join(medium.picture, ", ", &"#{served(medium, &1)} #{&1.width}w")
  end

  @doc "The region a deep link names, in words. Raises for a type with no words."
  @spec said_region(map()) :: String.t()
  def said_region(%{"type" => "temporal"} = address), do: span(address)

  def said_region(%{"type" => "spatiotemporal"} = address),
    do: "#{span(address)} · part of the picture"

  def said_region(%{"type" => "spatial"}), do: "Part of the picture"
  def said_region(%{"type" => "page"} = address), do: "Page #{address["page_number"]}"

  def said_region(%{"type" => "text_position"} = address) do
    unit = Words.capitalized("#{address["text_unit"]}s")

    "#{unit} #{address["start_offset"]} to #{address["end_offset"]}"
  end

  def said_region(%{"type" => "text_quote"} = address),
    do: "Passage “#{Words.isolated(address["quote_exact"])}”"

  def said_region(%{"type" => "track"} = address) do
    track = "#{Words.capitalized(to_string(address["stream_kind"]))} track"

    case address["stream_language"] do
      nil -> track
      language -> "#{track} · #{Languages.name(language)}"
    end
  end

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

  defp facts(%{"kind" => :address, "own" => own}) do
    held = for {key, %{"state" => "held", "value" => value}} <- own, into: %{}, do: {key, value}
    region = Map.put(held, "type", to_string(Map.fetch!(held, "selector_type")))
    source = Words.capitalized(Map.fetch!(held, "provenance"))

    [
      {"Region", "region", Field.held(said_region(region)), nil},
      {"Source", "provenance", Field.held(source), nil}
    ]
  end

  defp facts(%{"kind" => kind, "own" => own}) do
    units = Map.new(Fields.derived_fields(kind), &{&1["name"], unit_of(&1["derived"]["key"])})

    own
    |> Enum.map(fn {name, field} -> {Map.fetch!(@fields, name), name, field, units[name]} end)
    |> Enum.sort_by(&elem(&1, 0))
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
