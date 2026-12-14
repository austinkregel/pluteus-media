defmodule PluteusWeb.SurfaceLive do
  @moduledoc """
  The surface a holding's category is presented on ([spec-10] §12.1).

  A player for a film, a reader for an ebook, a viewer for a photograph. §12.1 gives
  each category one of these and they are whole screens rather than a band of §8.4's
  entity page, so §10.1 addresses them beneath the res: `/works/{id}/play`.

  Addressed under the work because a category is the work's. The surface answers no
  representation — the entity URI keeps spec-07 §4.1's contract and stays the carrier
  of a deep link — so there is nothing to negotiate here and this is a `live` route,
  which is also what lets the player survive moving between holdings.

  Which component a path reaches is the registry's answer and not this module's: a
  category whose surface is not the one asked for is not found, rather than shown
  something else.
  """

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Selection
  alias Pluteus.Dedup
  alias Pluteus.Events
  alias Pluteus.Events.Stopped
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Listening
  alias Pluteus.Listening.Corrections
  alias Pluteus.Listening.Facts
  alias Pluteus.Music.Release
  alias Pluteus.Paging
  alias Pluteus.Places
  alias Pluteus.Playback
  alias Pluteus.Playback.Subtitles
  alias Pluteus.Preferences
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Asset
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Registry
  alias Pluteus.Principals
  alias Pluteus.Reading
  alias Pluteus.Repo
  alias Pluteus.Representation
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Chrome
  alias PluteusWeb.GoneError
  alias PluteusWeb.Interface
  alias PluteusWeb.Members
  alias PluteusWeb.Native
  alias PluteusWeb.NextMember
  alias PluteusWeb.NotFoundError
  alias PluteusWeb.Pictures
  alias PluteusWeb.Settings
  alias PluteusWeb.Surfaces.Correction
  alias PluteusWeb.Surfaces.Listening, as: Listen
  alias PluteusWeb.Surfaces.Music
  alias PluteusWeb.Surfaces.Pages
  alias PluteusWeb.Surfaces.Player
  alias PluteusWeb.Surfaces.Reader
  alias PluteusWeb.Surfaces.Viewer
  alias PluteusWeb.TransportLive

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket) do
      Phoenix.PubSub.subscribe(Pluteus.PubSub, TransportLive.tab(socket.transport_pid))
      :ok = TransportLive.ask(socket.transport_pid)
      :ok = Presentation.subscribe()
    end

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:sounding, nil)
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:announcement, "")
     |> assign(:device_id, session["device_id"])
     |> assign(:preferences, Preferences.held_by(socket.assigns.principal_id))
     |> assign(:transport, Interface.transport(session))
     |> assign(:work, nil)
     |> assign(:starts_next?, false)
     |> declined()}
  end

  # A person who pressed play somewhere else arrives asking for this to start, and the
  # address they are left at does not say so: opening it again, or going back to it, is not
  # pressing play.
  @impl Phoenix.LiveView
  def handle_params(%{"id" => id, "playing" => _asked} = params, _uri, socket) do
    if connected?(socket) do
      {:noreply,
       socket
       |> assign(:starts_next?, true)
       |> push_patch(to: ~p"/works/#{id}/play", replace: true)}
    else
      handle_params(Map.delete(params, "playing"), nil, socket)
    end
  end

  def handle_params(%{"id" => id} = params, _uri, socket) do
    asked = Atom.to_string(socket.assigns.live_action)

    {:noreply,
     socket
     |> arrived(held!(id))
     |> assign(:asked, asked)
     |> showing(asked)
     |> reading(params["held"])}
  end

  # What belongs to the holding rather than to the page is put back when the page moves to
  # another holding, as a player does from one episode to the next. The same holding's
  # address changing — another copy of it, say — leaves all of it where it is.
  defp arrived(%{assigns: %{work: %{id: id}}} = socket, %{id: id} = work),
    do: assign(socket, work: work, refusal: nil)

  defp arrived(socket, work) do
    socket
    |> assign(
      work: work,
      refusal: nil,
      waiting: nil,
      chosen: %{audio: nil, subtitle: nil},
      liked: liked(socket.assigns),
      starting?: socket.assigns.starts_next?,
      starts_next?: false
    )
    |> declined()
  end

  # The subtitle track a person chose on the holding the page is leaving, or on one before it,
  # so the next episode opens with the same one where it has it.
  defp liked(%{chosen: %{subtitle: key}, subtitles: %{tracks: tracks}}) when is_binary(key),
    do: Enum.find(tracks, &(&1.key == key))

  defp liked(assigns), do: assigns[:liked]

  defp unenrolled do
    "This browser holds no enrolment, so there is nowhere to record what it plays."
  end

  # The queue's current entry, which the chrome's transport is carrying.
  defp playing(principal_id, profile) do
    case Playback.current(principal_id, profile) do
      nil -> nil
      showing -> showing.res_id
    end
  end

  # The selection a choice is for, named by the control that sent it, and the keys that
  # control offers.
  defp choices("audio", assigns),
    do: {:audio, Enum.map(assigns.carries.audio, &Integer.to_string(&1.index))}

  defp choices("subtitle", assigns),
    do: {:subtitle, for(t <- assigns.subtitles.tracks, Subtitles.showable?(t), do: t.key)}

  @impl Phoenix.LiveView
  def handle_event("choose-track", %{"kind" => kind, "key" => key}, socket) do
    {kind, offered} = choices(kind, socket.assigns)
    unless key in offered, do: raise("#{key} is not #{kind} this player offers")

    {:noreply,
     socket |> assign(:chosen, Map.put(socket.assigns.chosen, kind, key)) |> subtitled()}
  end

  def handle_event("captions-not-loaded", _params, socket) do
    {:noreply, put_flash(socket, :error, "This browser could not load the subtitles.")}
  end

  def handle_event("play-entry", _params, %{assigns: %{device_id: nil}} = socket) do
    {:noreply, put_flash(socket, :error, unenrolled())}
  end

  # Filled from the release and moved to the entry pressed, so what plays is the queue
  # the chrome's transport carries rather than a second medium on this page.
  def handle_event("play-entry", %{"index" => index}, socket) do
    %{principal_id: principal, device_id: device, profile: profile, work: work} = socket.assigns

    with :ok <- Playback.play(principal, device, work.id, profile),
         :ok <- Playback.jump(principal, device, String.to_integer(index)),
         :ok <- TransportLive.announce(principal) do
      {:noreply, socket |> assign(:playing, playing(principal, profile)) |> measuring()}
    else
      {:error, {:not_played, _category}} ->
        {:noreply, put_flash(socket, :error, "This is not something that plays.")}

      {:error, :no_queue} ->
        {:noreply, put_flash(socket, :error, "Nothing is held under this.")}

      {:error, :current_outside_queue} ->
        {:noreply, put_flash(socket, :error, "That is no longer an entry of the queue.")}
    end
  end

  def handle_event("pause", _params, socket) do
    :ok = TransportLive.pause(socket.transport_pid)

    {:noreply, socket}
  end

  def handle_event("queue-release", _params, %{assigns: %{device_id: nil}} = socket) do
    {:noreply, put_flash(socket, :error, unenrolled())}
  end

  # Put after whatever is already queued, leaving what is playing where it is. The
  # transport is told so its queue shows what was added.
  def handle_event("queue-release", _params, socket) do
    %{principal_id: principal, device_id: device, profile: profile, work: work} = socket.assigns

    with :ok <- Playback.enqueue(principal, device, work.id, profile),
         :ok <- TransportLive.announce(principal) do
      {:noreply, assign(socket, :announcement, "Added to the queue.")}
    else
      {:error, {:not_played, _category}} ->
        {:noreply, put_flash(socket, :error, "This is not something that plays.")}
    end
  end

  # §15.1, §15.2: a reading's name, credits, publisher and date, and a release's name,
  # label and date, are corrected where they are shown, as one field each, drafted here
  # and written only when recorded. The draft holds what the page said when it opened, so
  # what is recorded is what changed.
  #
  # The household's values are recorded beside the tags', which stay: a local value
  # outranks them and replaces nothing (spec-01 §7.4). A correction carries no assigner,
  # because one with an assigner is that person's alone (spec-01 §7.3) and a correction
  # is everyone's; who made it is the change feed's record, as for every catalog write.
  def handle_event("correct", _params, socket) do
    {:noreply,
     assign(socket, correcting: draft(kind(socket.assigns), socket.assigns), recorded: nil)}
  end

  def handle_event("leave-correction", _params, socket) do
    {:noreply, assign(socket, :correcting, nil)}
  end

  # The fields typed into, kept as typed, and each list of agents asked who is known by
  # what has been typed so far. The form sends every field it draws, so one missing is a
  # request this form did not make, and raises.
  def handle_event("draft", params, %{assigns: %{correcting: draft}} = socket) do
    find = Map.fetch!(params, "find")

    terms =
      socket.assigns
      |> kind()
      |> Correction.agent_fields()
      |> Map.new(&{&1, Map.fetch!(find, Atom.to_string(&1))})

    found =
      Map.new(terms, fn {field, term} ->
        {field, Corrections.known(known_as(field), term, socket.assigns.profile)}
      end)

    draft = %{
      draft
      | name: Map.fetch!(params, "name"),
        issued: Map.fetch!(params, "issued"),
        find: terms,
        found: found
    }

    {:noreply, socket |> assign(:correcting, draft) |> found_said(params["_target"], draft)}
  end

  def handle_event("draft-remove", %{"field" => key, "index" => index}, socket) do
    field = Correction.agent_field!(kind(socket.assigns), key)
    draft = socket.assigns.correcting

    {:noreply,
     assign(socket, :correcting, %{
       draft
       | values: Map.update!(draft.values, field, &List.delete_at(&1, String.to_integer(index)))
     })}
  end

  # Only what the list offered is taken: an agent it found, or the name typed as someone
  # new. Anything else sent is not something this surface offered, and raises.
  def handle_event("draft-add", %{"field" => key} = params, socket) do
    field = Correction.agent_field!(kind(socket.assigns), key)
    draft = socket.assigns.correcting
    chosen = offered!(draft, field, params)

    values =
      Map.update!(draft.values, field, fn held ->
        cond do
          field == :issuer -> [chosen]
          chosen.id && Enum.any?(held, &(&1.id == chosen.id)) -> held
          true -> held ++ [chosen]
        end
      end)

    {:noreply,
     assign(socket, :correcting, %{
       draft
       | values: values,
         find: Map.put(draft.find, field, ""),
         found: Map.put(draft.found, field, [])
     })}
  end

  def handle_event("record-correction", params, socket) do
    %{principal_id: principal, work: work, correcting: draft} = socket.assigns
    kind = kind(socket.assigns)

    draft = %{draft | name: Map.fetch!(params, "name"), issued: Map.fetch!(params, "issued")}

    case Corrections.record(
           principal,
           work.id,
           corrected_on(socket.assigns),
           changes(kind, draft)
         ) do
      {:ok, []} ->
        {:noreply,
         socket
         |> assign(:correcting, nil)
         |> acknowledged("Nothing differs from what it says now.")}

      {:ok, fields} ->
        kept = Correction.tags_kept(files(socket.assigns))

        {:noreply,
         socket
         |> assign(:correcting, nil)
         |> corrected()
         |> acknowledged("Recorded #{Correction.fields_in_words(kind, fields)}. #{kept}")}

      # Said where it was refused, and announced aloud, not only beside the field.
      {:error, refused} ->
        said =
          Corrections.fields()
          |> Enum.filter(&Map.has_key?(refused, &1))
          |> Enum.map_join(" ", &refused[&1])

        {:noreply,
         socket
         |> assign(:correcting, %{draft | refused: refused})
         |> assign(:announcement, "Nothing was recorded. #{said}")}
    end
  end

  def handle_event("put-back", %{"field" => key}, socket) do
    %{principal_id: principal, work: work} = socket.assigns
    kind = kind(socket.assigns)
    field = Correction.field!(kind, key)

    unless Map.has_key?(socket.assigns.corrected, field) do
      raise "#{key} of #{work.id} is not corrected, so there is nothing to put back"
    end

    :ok = Corrections.put_back(principal, work.id, corrected_on(socket.assigns), field)

    {:noreply,
     socket
     |> assign(:correcting, nil)
     |> corrected()
     |> acknowledged(Correction.put_back_said(kind, field))}
  end

  def handle_event("chapter", _params, %{assigns: %{device_id: nil}} = socket) do
    {:noreply, put_flash(socket, :error, unenrolled())}
  end

  # Pressing a chapter is asking to be taken there, so the reading is started and the
  # player is sent to where the chapter begins. The queue is filled first, because the
  # position is a position in what the player is carrying and a player carrying nothing
  # has nowhere to be taken to.
  def handle_event("chapter", %{"index" => index}, socket) do
    %{principal_id: principal, device_id: device, profile: profile, work: work} = socket.assigns
    chapter = Enum.at(socket.assigns.chapters, String.to_integer(index))

    with :ok <- Playback.play(principal, device, work.id, profile),
         :ok <- TransportLive.announce(principal),
         :ok <- TransportLive.seek(principal, chapter.start_ms) do
      {:noreply, assign(socket, :playing, playing(principal, profile))}
    else
      {:error, {:not_played, _category}} ->
        {:noreply, put_flash(socket, :error, "This is not something that plays.")}

      {:error, :no_queue} ->
        {:noreply, put_flash(socket, :error, "Nothing is held under this.")}
    end
  end

  def handle_event("from-start", _params, %{assigns: %{device_id: nil}} = socket) do
    {:noreply, put_flash(socket, :error, unenrolled())}
  end

  # The one alternative to resuming: the reading started, and the player sent to where it
  # begins. Told where to be rather than reported to have got there, for the reason a
  # chapter is.
  def handle_event("from-start", _params, socket) do
    %{principal_id: principal, device_id: device, profile: profile, work: work} = socket.assigns

    with :ok <- Playback.play(principal, device, work.id, profile),
         :ok <- TransportLive.announce(principal),
         :ok <- TransportLive.seek(principal, 0) do
      {:noreply, assign(socket, :playing, playing(principal, profile))}
    else
      {:error, {:not_played, _category}} ->
        {:noreply, put_flash(socket, :error, "This is not something that plays.")}

      {:error, :no_queue} ->
        {:noreply, put_flash(socket, :error, "Nothing is held under this.")}
    end
  end

  def handle_event("rail-toggle", _params, socket) do
    {:noreply, assign(socket, :rail_collapsed, not socket.assigns.rail_collapsed)}
  end

  # §16.1 puts a failure on the surface it happened on. Whether the bytes play is the
  # browser's answer and nothing on this side can establish it, so what is shown is what
  # the element reported, in words for a surface rather than the element's code (§8.5).
  def handle_event("medium-refused", %{"code" => code} = reported, socket) do
    {:noreply, assign(socket, :refusal, %{said: Player.refusal(code), detail: reported["said"]})}
  end

  # What the browser said when it was asked to start. A browser that plays nothing until a
  # person presses something on this page is waiting rather than failing.
  def handle_event("medium-not-started", %{"cause" => "NotAllowedError"}, socket) do
    {:noreply, assign(socket, :waiting, "This browser is waiting for you to press Play.")}
  end

  def handle_event("medium-not-started", %{"why" => why}, socket) do
    {:noreply, assign(socket, :waiting, "This browser would not start playing: #{why}")}
  end

  def handle_event("medium-not-staged", %{"why" => why}, socket) do
    {:noreply, put_flash(socket, :error, "This browser would not go full screen: #{why}")}
  end

  # §13.1. The element is where the position is, so nothing it reports is drawn here: the
  # page would be moving the thing that told it where it was.
  def handle_event("medium-position", %{"position_ms" => position, "playing" => playing?}, socket) do
    reported(socket, position, playing?)

    {:noreply, if(playing?, do: assign(socket, :waiting, nil), else: socket)}
  end

  # The end is the catalogue's figure for it, which is what finishing is measured against
  # (§13.2), and where the element stopped for a holding nothing measured.
  def handle_event("medium-finished", %{"position_ms" => position, "still" => still?}, socket) do
    at =
      case Addressing.get_extent(socket.assigns.res, :millisecond) do
        nil -> position
        %{magnitude: magnitude} -> magnitude
      end

    reported(socket, at, false)

    {:noreply, offered(socket, still?)}
  end

  # Taking the offer is the person asking, so that one starts. The interval running out is
  # not, so it is opened and waits.
  def handle_event("offer-take", _params, socket), do: {:noreply, moved_on(socket, true)}
  def handle_event("offer-cancel", _params, socket), do: {:noreply, declined(socket)}

  def handle_event("page", %{"to" => to}, socket) do
    {:noreply, at(socket, String.to_integer(to))}
  end

  def handle_event("page-to", %{"to" => to}, socket) do
    {:noreply, at(socket, String.to_integer(to))}
  end

  # A setting is the principal's own (§14.5), so one is written as soon as it is pressed
  # and read back from the store rather than held in this socket: a second surface open
  # on the same holding is set the same way. One handler serves every surface: what a
  # control carries is the key. A key no surface offers raises.
  def handle_event("prefer", %{"key" => key, "value" => value}, socket) do
    unless key in Settings.settable() do
      raise "#{key} is not a setting any surface offers"
    end

    {:ok, _written} = Preferences.set(socket.assigns.principal_id, key, value)

    {:noreply,
     socket
     |> assign(:preferences, Preferences.held_by(socket.assigns.principal_id))
     |> subtitled()}
  end

  # [spec-10] §15.4: a candidate's decision is made where the candidate is shown. Only a
  # place proposed for this holding is decided here, and only as proposed or as distinct
  # (spec-03 §8.3); anything else sent is not something this surface offered, and raises.
  # The decision is the principal's, attributed as every catalog write is.
  def handle_event("decide-place", %{"candidate" => id, "decision" => decision}, socket) do
    %{principal_id: principal, work: work} = socket.assigns
    chosen = Map.fetch!(%{"taken-here" => :place_of_capture, "not-here" => :distinct}, decision)

    unless Enum.any?(Places.proposed(work.id), &(&1.candidate_id == id)) do
      raise "#{id} is not a place proposed for #{work.id}"
    end

    {:ok, _decided} = Actor.as(principal, fn -> Dedup.decide(id, chosen, principal) end)

    {:noreply, placed(socket, "Recorded.")}
  end

  # §15.1: a place matching recorded is correctable where it is shown. Only an automatic
  # place of this holding is offered; anything else sent raises.
  def handle_event("reject-place", %{"place" => place_id}, socket) do
    %{principal_id: principal, work: work} = socket.assigns

    unless Enum.any?(
             Places.captured(work.id),
             &(&1.place_id == place_id and &1.provenance == :automatic)
           ) do
      raise "#{place_id} is not a place matching recorded for #{work.id}"
    end

    {:ok, _rejected} =
      Actor.as(principal, fn -> Dedup.reject_place(work.id, place_id, principal) end)

    {:noreply, placed(socket, "Recorded.")}
  end

  # §15.4: a decision about where a holding was taken is undone where it is shown. Only a
  # decision about this holding is offered; anything else sent raises.
  def handle_event("reconsider-place", %{"candidate" => id}, socket) do
    %{principal_id: principal, work: work} = socket.assigns

    unless Enum.any?(Places.decided(work.id), &(&1.candidate_id == id)) do
      raise "#{id} is not a decision about where #{work.id} was taken"
    end

    {:ok, _undone} = Actor.as(principal, fn -> Dedup.reconsider(id) end)

    {:noreply, placed(socket, "Undone.")}
  end

  # The text is made from the bytes on demand, so a reading opened before anything had
  # read it arrives while the job is still running. The surface asks again rather than
  # leaving a person to reload: a reading that fails records a finding, which is a state
  # of its own and ends the asking.
  @impl Phoenix.LiveView
  def handle_info(:read_again, socket) do
    {:noreply, reading(socket, socket.assigns.reader.copy.id)}
  end

  def handle_info(:page_again, socket) do
    {:noreply, socket |> assign(:looking, false) |> opened()}
  end

  # Every attempt ending is announced to every page, and only the pictures and the subtitles
  # this one draws change what it shows.
  def handle_info({:presentation, subject}, socket) do
    cond do
      subject in pictured(socket.assigns) ->
        {:noreply, socket |> release_covered() |> viewed()}

      Enum.any?(socket.assigns.subtitles.tracks, &(&1.subject == subject)) ->
        {:noreply, captioned(socket)}

      true ->
        {:noreply, socket}
    end
  end

  # What the player in this tab is playing now, or nothing while it is paused, so a
  # reading's primary action pauses the reading that is playing rather than starting it
  # again.
  def handle_info({:sounding, res_id}, socket) do
    {:noreply, assign(socket, :sounding, res_id)}
  end

  # A tick of an offer that has since been declined, or of the one before this one, is
  # counted against nothing.
  def handle_info({:offer_tick, offer}, %{assigns: %{offer: offer}} = socket) do
    case socket.assigns.offer_seconds do
      1 -> {:noreply, moved_on(socket, false)}
      left -> {:noreply, socket |> assign(:offer_seconds, left - 1) |> counting()}
    end
  end

  def handle_info({:offer_tick, _another}, socket), do: {:noreply, socket}

  # A position is recorded against the device reporting it, so a browser that is none keeps
  # none, which the player says beneath the picture. One too near the beginning or the end to
  # keep is the thresholds' answer (§13.2); a report the catalogue refuses is not, and
  # raises.
  defp reported(%{assigns: %{device_id: nil}}, _position, _playing?), do: :ok

  defp reported(%{assigns: assigns}, position, playing?) do
    report = %{
      principal_id: assigns.principal_id,
      device_id: assigns.device_id,
      res_id: assigns.res,
      position: position,
      unit: :millisecond,
      reported_at: DateTime.utc_now(),
      sequence: System.unique_integer([:monotonic, :positive]),
      playing: playing?
    }

    case Events.report_position(report) do
      {:ok, _kept} -> :ok
      {:discarded, _outcome} -> :ok
    end
  end

  # §12.4: only where a next member exists and this person has not turned the offer off.
  defp offered(socket, still?) do
    %{principal_id: principal, work: work, profile: profile} = socket.assigns

    with true <- NextMember.wanted?(principal),
         %{} = next <- Playback.following(work.id, principal, profile) do
      socket
      |> assign(
        offer: make_ref(),
        offering: next,
        offer_seconds: NextMember.seconds(principal, still?)
      )
      |> counting()
    else
      _nothing_to_offer -> declined(socket)
    end
  end

  defp counting(%{assigns: %{offer_seconds: nil}} = socket), do: socket

  defp counting(%{assigns: %{offer: offer}} = socket) do
    Process.send_after(self(), {:offer_tick, offer}, 1_000)

    socket
  end

  defp declined(socket), do: assign(socket, offer: nil, offering: nil, offer_seconds: nil)

  # Another holding a player presents is moved to within this page, which keeps the element
  # and so keeps full screen. Anything else a grouping may hold next is on a surface of its
  # own.
  defp moved_on(%{assigns: %{offering: next}} = socket, starts?) do
    if Surfaces.watched?(next.category) do
      socket
      |> assign(:starts_next?, starts?)
      |> push_patch(to: ~p"/works/#{next.work_id}/play")
      |> push_event("focus-entry", %{id: "player-play"})
    else
      push_navigate(socket, to: Members.path(next))
    end
  end

  # Clamped on the way in, so a copy of two pages is never open at the three hundredth
  # and a position pressed twice at the end stays at the end. Only the two page-turning
  # surfaces have a clause here; any other raises.
  defp at(%{assigns: %{surface: "reader"}} = socket, division) do
    at = division |> max(0) |> min(divisions(socket.assigns.reader.reading) - 1)

    update(socket, :reader, &%{&1 | division: at})
  end

  defp at(%{assigns: %{surface: "page reader"}} = socket, page) do
    socket
    |> assign(:page, page |> max(0) |> min((socket.assigns.pages || 1) - 1))
    |> opened()
  end

  defp divisions({:read, %{divisions: divisions}}), do: length(divisions)
  defp divisions({:absent, _state}), do: 1
  defp divisions({:absent, _state, _why}), do: 1

  # The four refusals, in the order the facts arrive. An identifier that is not one
  # names nothing; a work that is not held names nothing; one that was held and is not
  # stays refused rather than becoming someone else's; and a category presented
  # somewhere else is not presented here.
  defp held!(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:live, %{kind: :work} = work} <- Lifecycle.state(uuid) do
      work
    else
      :error ->
        raise NotFoundError, message: "#{id} is not an identifier"

      {:recycled, _res, recycling} ->
        raise GoneError,
          message: "this is in the recycle bin until #{recycling.purge_after}"

      {:purged, _res, _tombstone} ->
        raise GoneError, message: "this was purged, and the identifier will not be reused"

      _absent_or_another_kind ->
        raise NotFoundError, message: "no holding is held at #{id}"
    end
  end

  defp showing(socket, asked) do
    work = socket.assigns.work
    category = Catalog.category_of(work.id, Place.category_scheme())

    unless category && Surfaces.surface_of(category) == asked do
      raise NotFoundError, message: "this is not presented at #{asked}"
    end

    surface = Surfaces.category_presentation(category)["primary_surface"]

    socket
    |> assign(:category, category)
    |> assign(:surface, surface)
    |> assign(:name, named(work.id, socket.assigns.profile))
    |> assign(
      :playable,
      Playback.for_work(work.id, socket.assigns.principal_id, socket.assigns.profile)
    )
    |> watched()
    |> assign(
      :queue,
      queued(surface, work.id, socket.assigns.principal_id, socket.assigns.profile)
    )
    |> assign(:playing, playing(socket.assigns.principal_id, socket.assigns.profile))
    |> assign(:borne, borne(work.id))
    |> assign(:trickplay, trickplay(surface, borne(work.id)))
    |> assign(:poster, poster(surface, borne(work.id)))
    |> assign(:made, made(surface, work.id, borne(work.id), socket.assigns.profile))
    |> assign(
      :alternatives,
      alternatives(surface, work.id, socket.assigns.principal_id, socket.assigns.profile)
    )
    |> assign(
      :release,
      released(surface, work.id, socket.assigns.principal_id, socket.assigns.profile)
    )
    |> release_covered()
    |> viewed()
    |> measuring()
    |> assign_new(:correcting, fn -> nil end)
    |> assign_new(:recorded, fn -> nil end)
    |> assign_new(:page, fn -> 0 end)
    |> assign(:pages, paged(surface, borne(work.id)))
    |> opened()
    |> listening()
    |> release_corrected()
    |> assign(:facts, facts(surface, work, socket.assigns.profile))
    |> assign(:place, place(surface, work.id, socket.assigns))
    |> assign_new(:rail_collapsed, fn -> narrow?(surface) end)
  end

  # What the player's positions are recorded against, and where this person stopped.
  defp watched(%{assigns: %{surface: "player"}} = socket) do
    %{work: work, principal_id: principal, device_id: device, profile: profile} = socket.assigns
    res = Playback.manifestation_for(work.id, principal, profile)

    socket
    |> assign(
      res: res,
      stopped: res && Stopped.of(principal, res, device),
      carries: carries(socket.assigns.playable)
    )
    |> captioned()
  end

  defp watched(socket),
    do:
      assign(socket,
        res: nil,
        stopped: nil,
        carries: carries_nothing(),
        subtitles: unsubtitled()
      )

  defp carries({:ok, playable}), do: Playback.medium(playable)
  defp carries({:error, _refusal}), do: carries_nothing()

  defp carries_nothing, do: %{audio: [], subtitle: [], chapters: []}

  defp unsubtitled, do: %{tracks: [], in_use: nil, shown: {:hidden, :nothing}, audio: nil}

  # The subtitle tracks as they stand, asking for any whose cues have not been read. Each
  # attempt ending brings the page back here.
  defp captioned(%{assigns: %{playable: {:ok, playable}, carries: carries}} = socket) do
    tracks = Subtitles.tracks(playable, carries.subtitle)
    if connected?(socket), do: Subtitles.ask(tracks)

    socket
    |> assign(:subtitles, %{unsubtitled() | tracks: tracks})
    |> carried_over()
    |> subtitled()
  end

  defp captioned(socket), do: assign(socket, :subtitles, unsubtitled())

  defp carried_over(%{assigns: %{chosen: %{subtitle: nil} = chosen} = assigns} = socket) do
    case Subtitles.alike(assigns.subtitles.tracks, assigns.liked) do
      nil -> socket
      track -> assign(socket, :chosen, %{chosen | subtitle: track.key})
    end
  end

  defp carried_over(socket), do: socket

  # Which subtitle track is in use and whether it is shown, which follow from what this
  # person chose, what they prefer and the audio playing.
  defp subtitled(%{assigns: %{subtitles: subtitles, preferences: preferences} = assigns} = socket) do
    in_use = Subtitles.in_use(subtitles.tracks, assigns.chosen.subtitle, preferences)
    audio = heard(assigns.carries.audio, assigns.chosen.audio)

    assign(socket, :subtitles, %{
      subtitles
      | in_use: in_use,
        audio: audio,
        shown: Subtitles.shown(in_use, audio, preferences)
    })
  end

  # The language of the audio playing: the track the file marks default, or its first, which
  # is the one a browser plays.
  defp heard(tracks, key) do
    playing =
      Enum.find(tracks, &(Integer.to_string(&1.index) == key)) ||
        Enum.find(tracks, & &1.default?) || List.first(tracks)

    playing && playing.language
  end

  # What the reader needs and no other surface pays for: which copy is being read, its
  # text, what people have marked in it, and how this principal has asked to be read to.
  #
  # The copy is named by the surface's own parameter rather than by an address of its
  # own, so a copy named and not held is not found — the same answer as a work nobody
  # holds, since both name something the household does not have.
  defp reading(%{assigns: %{surface: "reader"}} = socket, named) do
    copies = Reading.copies(socket.assigns.work.id)
    copy = copy!(copies, named)
    open = socket.assigns[:reader] || opened()

    socket
    |> assign(:reader, %{
      open
      | copy: copy,
        held_as: Enum.map(copies, &Map.put(&1, :reading?, reading?(&1, copy))),
        reading: read(copy),
        marks: marked(copy, socket.assigns.profile),
        credited: Reading.credited(socket.assigns.work.id, socket.assigns.profile),
        stated: copy && Reading.stated(copy.id)
    })
    |> awaited()
  end

  defp reading(socket, _named), do: assign(socket, :reader, nil)

  # What a reading carries across a patch: where in it a person is. Moving to another
  # copy keeps it, since a person who was ten pages in is ten pages into the book rather
  # than into one file of it.
  defp opened do
    %{
      copy: nil,
      held_as: [],
      reading: {:absent, "not_held"},
      marks: [],
      credited: [],
      stated: nil,
      division: 0
    }
  end

  defp copy!([], _named), do: nil
  defp copy!([first | _rest], nil), do: first

  defp copy!(copies, named) do
    Enum.find(copies, fn copy -> copy.id == named end) ||
      raise NotFoundError, message: "no copy of this is held at #{named}"
  end

  defp reading?(_copy, nil), do: false
  defp reading?(copy, reading), do: copy.id == reading.id

  defp read(nil), do: {:absent, "not_held"}
  defp read(copy), do: Reading.read(copy.id)

  defp marked(nil, _profile), do: []

  defp marked(copy, profile) do
    marks = Reading.marks(copy.id)
    people = Principals.people(Enum.map(marks, & &1.principal_id))
    names = people |> Map.values() |> Resolution.resolve_many(profile)

    for mark <- marks do
      person = people[mark.principal_id]

      Map.put(mark, :by, person && names[person] && names[person].nomen_string)
    end
  end

  # Nothing has read the text out of these bytes yet, so this asks for it and comes back
  # to look. The division is clamped on arrival, since a copy of two pages cannot be open
  # at the three hundredth.
  defp awaited(socket) do
    socket = at(socket, socket.assigns.reader.division)

    case socket.assigns.reader.reading do
      {:absent, "not_yet_examined"} ->
        :queued = Reading.ask(socket.assigns.reader.copy.id)
        if connected?(socket), do: Process.send_after(self(), :read_again, 2_000)
        socket

      _read_or_absent_for_good ->
        socket
    end
  end

  # Surfaces showing a medium collapse the rail; those listing tracks or chapters do not.
  defp narrow?("player"), do: true
  defp narrow?("reader"), do: true
  defp narrow?("scan beside its transcript"), do: true
  defp narrow?("page reader"), do: true
  defp narrow?("viewer in a justified grid"), do: true
  defp narrow?("transport and queue"), do: false
  defp narrow?("transport and chapter list"), do: false

  # §11.1's graded widths of the page being read, and §11.2's box.
  #
  # Widths not yet made are queued and the surface looks again, so a page arrives without
  # anybody reloading. The page after this one is asked for as well, so turning to it finds
  # it already made.
  defp opened(%{assigns: %{surface: "page reader", pages: pages, borne: borne}} = socket)
       when is_integer(pages) and is_binary(borne) do
    page = socket.assigns.page
    shown = Paging.open(borne, page)

    Paging.ask(borne, page)
    if page + 1 < pages, do: Paging.ask(borne, page + 1)

    socket
    |> assign_new(:looking, fn -> false end)
    |> assign(:shown, shown)
    |> assign(:reserved, Paging.reserve(shown, socket.assigns.category))
    |> looking(shown)
  end

  defp opened(socket) do
    socket
    |> assign(:shown, {:absent, "not_held"})
    |> assign(:reserved, nil)
    |> assign_new(:looking, fn -> false end)
  end

  # What the chapter list needs: how the container says the reading is divided, who it
  # credits in which role, and the cover it is known by.
  #
  # §11.2's box is the cover's: a reading has no shape of its own, so the box takes the
  # cover's where there is one and the figure §20 names for the category where there is
  # not.
  defp listening(%{assigns: %{surface: "transport and chapter list"}} = socket) do
    %{work: work, profile: profile, borne: borne, category: category} = socket.assigns
    cover = borne && covered(borne, work.id)

    socket
    |> assign(:chapters, chaptered(borne, profile))
    |> assign(:reading, listened(socket))
    |> assign(:corrected, if(borne, do: Corrections.corrected(work.id, borne), else: %{}))
    |> assign(:cover, cover)
    |> assign(:reserved, if(cover, do: cover.ratio, else: Geometry.reserve(nil, category)))
  end

  defp listening(socket) do
    socket
    |> assign(:chapters, [])
    |> assign(:reading, nil)
    |> assign(:corrected, %{})
    |> assign(:cover, nil)
  end

  # What the household corrected of a release, which is recorded on the release's own
  # manifestation as a reading's is on the one carrying it.
  defp release_corrected(%{assigns: %{release: %{album: album}, work: work}} = socket) do
    corrected = Corrections.corrected(work.id, album.id)

    assign(socket, :corrected, Map.take(corrected, Correction.fields(:release)))
  end

  defp release_corrected(%{assigns: %{release: nil}} = socket), do: socket

  # Who wrote and read it, what is known of its bytes and where the principal stopped. A
  # reading nothing carries has no bytes and nowhere to have stopped, which is the
  # refusal's to say.
  defp listened(%{assigns: %{borne: nil}}), do: nil

  defp listened(%{assigns: assigns}) do
    Facts.of(
      assigns.work.id,
      assigns.borne,
      assigns.principal_id,
      assigns.device_id,
      assigns.profile
    )
  end

  defp chaptered(nil, _profile), do: []
  defp chaptered(borne, profile), do: Listening.chapters(borne, profile)

  # What is corrected on this surface: a reading, or a release. No other surface draws
  # the form, so a correction asked of one raises here.
  defp kind(%{surface: "transport and chapter list"}), do: :reading
  defp kind(%{surface: "transport and queue", release: %{}}), do: :release

  # The manifestation a correction is recorded on: the one carrying a reading, and the
  # release's own, which is where its label and date are read from.
  defp corrected_on(assigns) do
    case kind(assigns) do
      :reading -> assigns.borne
      :release -> assigns.release.album.id
    end
  end

  # How many files the tags being corrected were read from.
  defp files(assigns) do
    case kind(assigns) do
      :reading -> assigns.reading.held_in.files
      :release -> assigns.release.files
    end
  end

  # What the page says now, which the draft starts from and is compared with: a field the
  # draft still says the same of is not recorded.
  defp draft(:reading, %{name: name, reading: reading, work: work}) do
    values = %{
      author: agents_in(reading, :author),
      narrator: agents_in(reading, :narrator),
      issuer: Enum.map(reading.issuers, &%{id: &1.id, name: &1.name})
    }

    drafted(:reading, name, values, Corrections.date(work.id) || "", %{})
  end

  # A release whose tracks state different dates has no one date for the field to begin
  # from, and says so beneath it rather than that the tags state none.
  defp draft(:release, %{name: name, release: release}) do
    {issued, several} =
      case release.dated do
        nil -> {"", %{}}
        {:one, date} -> {date, %{}}
        {:several, dates} -> {"", %{issued: dates}}
      end

    drafted(:release, name, %{issuer: release.issuers}, issued, several)
  end

  defp drafted(kind, name, values, issued, several) do
    agents = Correction.agent_fields(kind)

    %{
      was: Map.merge(values, %{name: name, issued: issued}),
      name: name,
      issued: issued,
      values: values,
      find: Map.new(agents, &{&1, ""}),
      found: Map.new(agents, &{&1, []}),
      several: several,
      refused: %{}
    }
  end

  defp agents_in(reading, role) do
    case Enum.find(reading.credits, &(&1.role == role)) do
      nil -> []
      credit -> Enum.map(credit.agents, &%{id: &1.id, name: &1.name})
    end
  end

  defp known_as(:issuer), do: :issuer
  defp known_as(role) when role in [:author, :narrator], do: :credited

  defp offered!(draft, field, %{"id" => id}) do
    case Enum.find(draft.found[field], &(&1.id == id)) do
      nil -> raise "#{id} was not offered as #{field}"
      agent -> %{id: agent.id, name: agent.name}
    end
  end

  defp offered!(draft, field, %{"name" => name}) do
    term = String.trim(draft.find[field])

    unless term != "" and name == term do
      raise "#{inspect(name)} was not offered as someone new for #{field}"
    end

    %{id: nil, name: term}
  end

  defp changes(kind, draft) do
    now =
      Map.merge(draft.values, %{name: String.trim(draft.name), issued: String.trim(draft.issued)})

    for field <- Correction.fields(kind), now[field] != draft.was[field], into: %{} do
      {field, now[field]}
    end
  end

  # The page read again from what is now in force, after the household recorded or put
  # back something.
  defp corrected(%{assigns: %{work: work, profile: profile} = assigns} = socket) do
    socket = assign(socket, :name, named(work.id, profile))

    case kind(assigns) do
      :reading ->
        listening(socket)

      :release ->
        socket
        |> assign(:release, released(assigns.surface, work.id, assigns.principal_id, profile))
        |> release_covered()
        |> release_corrected()
    end
  end

  defp acknowledged(socket, said), do: assign(socket, recorded: said, announcement: said)

  # §17.7: what a field finding someone found is said through the shell's live region,
  # which is rendered unconditionally, rather than one drawn with the form. Only the field
  # typed into speaks; a change to any other field says nothing of it.
  defp found_said(socket, ["find", key], draft) do
    kind = kind(socket.assigns)
    field = Correction.agent_field!(kind, key)
    term = String.trim(draft.find[field])
    offers = Correction.offers(kind, field, term, draft.found[field])

    assign(socket, :announcement, Correction.found_in_words(kind, field, term, offers))
  end

  defp found_said(socket, [other], _draft) when other in ["name", "issued"], do: socket

  # The cover a reading is known by: a cover held beside it, or else the picture its own
  # file carries (spec-07 §6.4 answers a cover the same two ways). Where the cover's width
  # is not made yet it is made while the page waits, as spec-07's cover art is: a page
  # cannot retry an image that answered 202, and one picture is quick to scale.
  @cover_profile "image-640"

  defp covered(borne, work_id) do
    case Presentation.cover(@cover_profile, borne, work_id) do
      nil -> nil
      {from, subject} -> drawn(subject, from)
    end
  end

  defp drawn(subject, from) do
    held =
      case Presentation.get(subject, @cover_profile) do
        nil ->
          {:ok, made} = Generate.run(subject, @cover_profile)
          made

        held ->
          held
      end

    %{
      from: from,
      at: "/#{Native.paths()[:manifestation]}/#{subject}/presentation/#{@cover_profile}",
      ratio: Geometry.ratio(held.width, held.height)
    }
  end

  # One look pending at a time, so turning several pages while the first is still being
  # made does not leave a look in flight for each of them. A page a tool tried and could
  # not make ends the looking, because nothing about it will change on another look.
  defp looking(socket, {:absent, "not_yet_examined"}) do
    if connected?(socket) and not socket.assigns.looking do
      Process.send_after(self(), :page_again, 2_000)
      assign(socket, :looking, true)
    else
      socket
    end
  end

  defp looking(socket, _made_or_absent_for_good), do: assign(socket, :looking, false)

  # How many pages there are to turn, which placement counted from the archive's own
  # entries (spec-01 §8.4). Nil where nothing counted them: §12.3's position is against
  # the whole, so a holding with no figure has nowhere to be in it.
  defp paged("page reader", borne) when is_binary(borne) do
    case Addressing.get_extent(borne, :page) do
      nil -> nil
      %{magnitude: pages} -> pages
    end
  end

  defp paged(_another_surface, _borne), do: nil

  # §11.3's trickplay: the frames a person scrubbing is shown, as one sprite with the
  # figures needed to find a frame in it. Asked for where it is not held yet, so the
  # second visit has it; the first shows none rather than a broken picture, because an
  # absent artefact is a state and not a failure (§11.6).
  defp trickplay("player", borne) when is_binary(borne) do
    profile = Registry.trickplay()

    case Presentation.get(borne, Map.fetch!(profile, "name")) do
      nil ->
        Presentation.ask(borne, Map.fetch!(profile, "name"))
        nil

      %Asset{descriptor: descriptor} = held ->
        %{
          at: "/#{Native.paths()[:manifestation]}/#{borne}/presentation/#{held.profile}",
          interval: Map.fetch!(descriptor, "frame_interval_ms"),
          columns: Map.fetch!(descriptor, "tile_columns"),
          frames: Map.fetch!(descriptor, "frames"),
          frame_width: Map.fetch!(descriptor, "frame_width"),
          frame_height: div(held.height, Map.fetch!(descriptor, "tile_rows"))
        }
    end
  end

  defp trickplay(_another_surface, _borne), do: nil

  # §11.3's key frame, which the picture shows until the medium plays. Asked for where it
  # is not held yet, as trickplay is, and absent until it is.
  defp poster("player", borne) when is_binary(borne) do
    profile = Map.fetch!(Registry.key_frame(), "name")

    case Presentation.get(borne, profile) do
      nil ->
        Presentation.ask(borne, profile)
        nil

      %Asset{} = held ->
        "/#{Native.paths()[:manifestation]}/#{borne}/presentation/#{held.profile}"
    end
  end

  defp poster(_another_surface, _borne), do: nil

  # Who made the holding and when the copy being played was issued, each only where it is
  # recorded. Only the player's band says it; the chapter list says its credits by role.
  defp made("player", work_id, borne, profile) do
    makers =
      work_id
      |> Listening.credited(profile)
      |> Enum.flat_map(& &1.names)
      |> Enum.uniq()

    issued = borne && Reading.stated(borne)

    Enum.reject([makers != [] && Enum.join(makers, ", "), issued], &(&1 in [nil, false]))
  end

  defp made(_another_surface, _work_id, _borne, _profile), do: []

  # §8.1: the alternatives are reachable in one action from where the primary action is,
  # and that action states how many there are. The other versions are listed on the
  # holding's own page, so the door leads there.
  defp alternatives(surface, work_id, principal_id, profile)
       when surface in ["player", "transport and queue"] do
    case Selection.for_principal(work_id, principal_id, profile) do
      %{alternatives: 0} -> nil
      %{alternatives: count} -> %{count: count, at: ~p"/works/#{work_id}" <> "#entity-band-5"}
    end
  end

  defp alternatives(_another_surface, _work_id, _principal_id, _profile), do: nil

  # What the queue surface shows of a release: everything §8.4's bands hold, read once
  # for the page. A recording is played from the same surface and is no release, so it
  # has none, and the surface lists the queue it fills.
  defp released("transport and queue", work_id, principal_id, profile) do
    case Pluteus.Music.album_of_work(work_id, profile) do
      nil -> nil
      album -> Release.of(album, principal_id, profile)
    end
  end

  defp released(_another_surface, _work_id, _principal_id, _profile), do: nil

  # What a tool computed of the track the transport is carrying, where that track is on
  # this release. Read again whenever the track changes, so the card describes what is
  # playing rather than what was playing when the page opened.
  defp measuring(%{assigns: %{release: %{queued_at: queued_at}, playing: playing}} = socket)
       when is_map_key(queued_at, playing) do
    assign(socket, :measured, Release.measured(playing))
  end

  defp measuring(socket), do: assign(socket, :measured, nil)

  # A release's cover held beside it, at the width its band draws, with the state it is
  # in until that width is made.
  defp release_covered(%{assigns: %{release: %{cover: cover}}} = socket) when is_binary(cover),
    do: assign(socket, :release_cover, Pictures.of([{:cover, cover}], "image-640")[:cover])

  defp release_covered(socket), do: assign(socket, :release_cover, nil)

  # A photograph at the widest width the viewer draws, and the graded widths held of it
  # for the browser to choose among. Nil where no file is held: a manifestation the
  # household describes and holds no bytes for has nothing to draw (spec-01 §5.2).
  @viewed_profile "image-2048"

  defp viewed(%{assigns: %{surface: "viewer in a justified grid", borne: borne}} = socket)
       when is_binary(borne) do
    case Presentation.classification(borne) do
      nil -> assign(socket, :viewed, nil)
      _placed -> assign(socket, :viewed, pictured_photograph(borne))
    end
  end

  defp viewed(socket), do: assign(socket, :viewed, nil)

  defp pictured_photograph(borne) do
    held = MapSet.new(Presentation.for_subject(borne), & &1.profile)

    %{
      picture:
        Pictures.of([{:picture, borne}], @viewed_profile)[:picture] ||
          raise(
            "#{borne} is looked at as a photograph and its file is not one a picture " <>
              "can be made from"
          ),
      widths: Enum.filter(Registry.image_profiles(), &MapSet.member?(held, &1["name"]))
    }
  end

  defp pictured(assigns) do
    for key <- [:release_cover, :viewed],
        %{subject: subject} <- [picture_of(key, assigns[key])],
        do: subject
  end

  defp picture_of(:viewed, %{picture: picture}), do: picture
  defp picture_of(_key, picture), do: picture

  # The manifestation the holding is carried by, which is the address an image profile
  # is asked for at (§11.1).
  defp borne(work_id) do
    with [expression | _rest] <- Catalog.expressions_of(work_id),
         [manifestation | _more] <- Catalog.manifestations_of(expression.id) do
      manifestation.id
    else
      _nothing_embodies_it -> nil
    end
  end

  # What the catalog holds about the holding, said as the representation already says it,
  # and only where a surface shows it.
  #
  # A field nobody has looked at is left out rather than said as a blank — §5.2's absence
  # states are the entity page's to report, and this surface is the medium's. The name is
  # left out too, since the band above already carries it.
  defp facts("viewer in a justified grid", work, profile) do
    for {field, %{"state" => "held", "value" => value}} <- Representation.of(work, profile),
        field != "name",
        is_binary(value) or is_integer(value),
        do: {said_field(field), value}
  end

  defp facts(_another_surface, _work, _profile), do: []

  # Where a photograph was taken, said by the names of the place and of every place
  # containing it, so a region reads as a region ([spec-10] §5.3), each name a list item
  # of its own so its direction is its own (§7). Every value here is correctable from
  # where it is shown (§15.1, §15.4): a place matching recorded can be said to be wrong, a
  # proposal taken or declined, and any decision undone. Where no place is recorded the
  # field's state is said instead (§5.2). Only the viewer shows it.
  defp place("viewer in a justified grid", work_id, assigns) do
    captured = Places.captured(work_id)
    proposed = Places.proposed(work_id)
    decided = Places.decided(work_id)

    ids =
      Enum.uniq(
        Enum.flat_map(captured, &[&1.place_id | &1.within]) ++
          Enum.map(proposed ++ decided, & &1.place_id)
      )

    names = named_or_composed(ids, assigns.profile)
    said = fn ids -> Enum.map(ids, &Map.fetch!(names, &1)) end
    accepted = for %{decision: :place_of_capture} = d <- decided, into: %{}, do: {d.place_id, d}

    %{
      captured:
        Enum.map(captured, fn place ->
          %{
            place_id: place.place_id,
            said: said.([place.place_id | place.within]),
            provenance: place.provenance,
            undo: place.provenance == :local && Map.fetch!(accepted, place.place_id).candidate_id
          }
        end),
      absent: if(captured == [], do: absence(assigns.work, assigns.profile)),
      proposed:
        Enum.map(proposed, fn place ->
          %{candidate_id: place.candidate_id, said: said.([place.place_id])}
        end),
      declined:
        for %{decision: :distinct} = place <- decided do
          %{candidate_id: place.candidate_id, said: said.([place.place_id])}
        end
    }
  end

  defp place(_another_surface, _work_id, _assigns), do: nil

  # §15.2: an accepted correction is acknowledged visibly — the panel says what is now
  # recorded, a declined place included — and in words the chrome's live region announces.
  defp placed(socket, acknowledgement) do
    socket
    |> assign(:place, place(socket.assigns.surface, socket.assigns.work.id, socket.assigns))
    |> assign(:announcement, acknowledgement)
  end

  # The state the representation reports for a work's place of capture where none is
  # recorded: the same field, in the same words, as every other surface says it.
  defp absence(work, profile) do
    %{"state" => state} = Representation.of(work, profile)["related"]["place_of_capture"]
    state
  end

  # [spec-10] §5.3: a res resolution returns no displayable name for is named by §6.3's
  # composed name, never left out and never a crash.
  defp named_or_composed(ids, profile) do
    resolved = Resolution.resolve_many(ids, profile)
    unnamed = Enum.reject(ids, &Map.has_key?(resolved, &1))

    composed =
      Repo.all(from r in Res, where: r.id in ^unnamed)
      |> ComposedName.for_many(profile)

    Map.new(ids, fn id ->
      case resolved do
        %{^id => nomen} -> {id, nomen.nomen_string}
        _unresolved -> {id, Map.fetch!(composed, id)}
      end
    end)
  end

  defp said_field(field), do: field |> String.replace("_", " ") |> String.capitalize()

  # A release is its tracks, so what a transport plays through is the queue the work
  # resolves to. A holding that is a member of nothing is a queue of one. Only the surface
  # listing it pays for it: an episode's would be every episode of its series.
  defp queued("transport and queue", work_id, principal_id, profile) do
    {entries, _index} = Playback.queue_for(work_id, principal_id, profile)
    names = entries |> Enum.map(& &1.res_id) |> Resolution.resolve_many(profile)

    for %{res_id: id} <- entries do
      %{
        res_id: id,
        name: names[id] && names[id].nomen_string,
        playable: Playback.for_manifestation(id)
      }
    end
  end

  defp queued(_another_surface, _work_id, _principal_id, _profile), do: []

  defp named(work_id, profile) do
    Resolution.resolve_many([work_id], profile)[work_id].nomen_string
  end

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
      carries_medium={@surface == "player"}
      rail_collapsed={@rail_collapsed}
    >
      <div id="presented" class="flex h-full min-h-0 w-full flex-col">
        <Layouts.flash_group flash={@flash} />

        <.presented
          surface={@surface}
          work={@work}
          name={@name}
          category={@category}
          playable={@playable}
          queue={@queue}
          playing={@playing}
          chosen={@chosen}
          carries={@carries}
          subtitles={@subtitles}
          borne={@borne}
          facts={@facts}
          place={@place}
          reader={@reader}
          preferences={@preferences}
          refusal={@refusal}
          trickplay={@trickplay}
          made={@made}
          alternatives={@alternatives}
          poster={@poster}
          page={@page}
          pages={@pages}
          shown={@shown}
          reserved={@reserved}
          chapters={@chapters}
          reading={@reading}
          cover={@cover}
          release={@release}
          release_cover={@release_cover}
          viewed={@viewed}
          measured={@measured}
          correcting={@correcting}
          recorded={@recorded}
          corrected={@corrected}
          sounding={@sounding}
          res={@res}
          kept?={@device_id != nil}
          stopped={@stopped}
          starting?={@starting?}
          waiting={@waiting}
          offering={@offering}
          offer_seconds={@offer_seconds}
        />
      </div>
    </Chrome.shell>
    """
  end

  # Matched on the surface §12.1 names, not on the path it is addressed at: a path carries
  # several surfaces, and an album and a film share one while sharing nothing else. A
  # surface the registry names that nothing here renders fails here.
  attr :surface, :string, required: true
  attr :work, :map, required: true
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :playable, :any, required: true
  attr :queue, :list, required: true
  attr :playing, :any, required: true
  attr :chosen, :map, required: true
  attr :carries, :map, required: true
  attr :subtitles, :map, required: true
  attr :borne, :any, required: true
  attr :facts, :list, required: true
  attr :place, :any, required: true
  attr :reader, :any, required: true
  attr :preferences, :map, required: true
  attr :refusal, :any, required: true
  attr :trickplay, :any, required: true
  attr :made, :list, required: true
  attr :alternatives, :any, required: true
  attr :poster, :any, required: true
  attr :page, :integer, required: true
  attr :pages, :any, required: true
  attr :shown, :any, required: true
  attr :reserved, :any, required: true
  attr :chapters, :list, required: true
  attr :reading, :any, required: true
  attr :cover, :any, required: true
  attr :release, :any, required: true
  attr :release_cover, :any, required: true
  attr :viewed, :any, required: true
  attr :measured, :any, required: true
  attr :correcting, :any, required: true
  attr :recorded, :any, required: true
  attr :corrected, :map, required: true
  attr :sounding, :any, required: true
  attr :res, :any, required: true
  attr :kept?, :boolean, required: true
  attr :stopped, :any, required: true
  attr :starting?, :boolean, required: true
  attr :waiting, :any, required: true
  attr :offering, :any, required: true
  attr :offer_seconds, :any, required: true

  defp presented(%{surface: "player"} = assigns) do
    ~H"""
    <Player.surface
      work={@work}
      name={@name}
      category={@category}
      playable={@playable}
      carries={@carries}
      chosen={@chosen}
      subtitles={@subtitles}
      preferences={@preferences}
      refusal={@refusal}
      trickplay={@trickplay}
      made={@made}
      alternatives={@alternatives}
      poster={@poster}
      res={@res}
      kept?={@kept?}
      stopped={@stopped}
      starting?={@starting?}
      waiting={@waiting}
      offering={@offering}
      offer_seconds={@offer_seconds}
    />
    """
  end

  defp presented(%{surface: "transport and queue"} = assigns) do
    ~H"""
    <Music.surface
      name={@name}
      category={@category}
      queue={@queue}
      playing={@playing}
      release={@release}
      cover={@release_cover}
      alternatives={@alternatives}
      measured={@measured}
      correcting={@correcting}
      recorded={@recorded}
      corrected={@corrected}
    />
    """
  end

  defp presented(%{surface: "transport and chapter list"} = assigns) do
    ~H"""
    <Listen.surface
      name={@name}
      category={@category}
      playable={@playable}
      chapters={@chapters}
      reading={@reading}
      cover={@cover}
      reserved={@reserved}
      correcting={@correcting}
      recorded={@recorded}
      corrected={@corrected}
      sounding?={@sounding != nil and @sounding == @borne}
    />
    """
  end

  defp presented(%{surface: "reader"} = assigns) do
    ~H"""
    <Reader.surface
      work={@work}
      name={@name}
      category={@category}
      credited={@reader.credited}
      stated={@reader.stated}
      reading={@reader.reading}
      division={@reader.division}
      held_as={@reader.held_as}
      marks={@reader.marks}
      preferences={@preferences}
    />
    """
  end

  defp presented(%{surface: "scan beside its transcript"} = assigns),
    do: ~H|<.bare name={@name} />|

  defp presented(%{surface: "page reader"} = assigns) do
    ~H"""
    <Pages.surface
      name={@name}
      category={@category}
      borne={@borne}
      page={@page}
      pages={@pages}
      shown={@shown}
      reserved={@reserved}
    />
    """
  end

  defp presented(%{surface: "viewer in a justified grid"} = assigns) do
    ~H"""
    <Viewer.surface
      name={@name}
      category={@category}
      borne={@borne}
      viewed={@viewed}
      facts={@facts}
      place={@place}
    />
    """
  end

  attr :name, :string, required: true

  defp bare(assigns) do
    ~H"""
    <div class="mx-auto max-w-measure px-4 py-10 sm:px-6">
      <h1 dir="auto" class="text-title-lg font-medium text-on-surface-strong">{@name}</h1>
    </div>
    """
  end
end
