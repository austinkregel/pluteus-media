defmodule PluteusWeb.TransportLive do
  @moduledoc """
  The player, as a LiveView of its own ([spec-10] §12.3).

  Rendered sticky, so it is not torn down or remounted when a surface around it changes.
  A replaced media element stops playback.

  It owns the queue's current entry and what the client is doing with it. A surface that
  starts something announces it on the principal's topic, which every device the principal
  plays on receives.
  """
  use PluteusWeb, :live_view

  alias Pluteus.Catalog.Profile
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Playback
  alias Pluteus.Preferences
  alias Pluteus.Presentation
  alias PluteusWeb.NextMember
  alias PluteusWeb.Pictures
  alias PluteusWeb.Transport

  @doc """
  The topic a surface announces on when it starts something.
  """
  @spec topic(Ecto.UUID.t()) :: String.t()
  def topic(principal_id), do: "transport:#{principal_id}"

  @doc """
  Tells this principal's player that the queue has moved.
  """
  @spec announce(Ecto.UUID.t()) :: :ok
  def announce(principal_id) do
    Phoenix.PubSub.broadcast(Pluteus.PubSub, topic(principal_id), :queue_moved)
  end

  @doc """
  Tells this principal's player to go to a position in what it is carrying.

  Seeking is a person's request. It is not a session report (§13.2).
  """
  @spec seek(Ecto.UUID.t(), non_neg_integer()) :: :ok
  def seek(principal_id, position_ms) do
    Phoenix.PubSub.broadcast(Pluteus.PubSub, topic(principal_id), {:seek, position_ms})
  end

  @doc """
  The topic this player and the surface beside it in one browser tab speak on.

  A tab's LiveViews share one connection, which identifies the tab. A surface subscribed
  here receives `{:sounding, res_id | nil}` on each change: what this tab's player is
  sounding, or nil while it is paused or carrying nothing.
  """
  @spec tab(pid()) :: String.t()
  def tab(connection), do: "transport-tab:#{inspect(connection)}"

  @doc """
  Asks the player in this tab to report what it is sounding.
  """
  @spec ask(pid()) :: :ok
  def ask(connection) do
    Phoenix.PubSub.broadcast_from(Pluteus.PubSub, self(), tab(connection), :sounding?)
  end

  @doc """
  Pauses the player in this tab.
  """
  @spec pause(pid()) :: :ok
  def pause(connection) do
    Phoenix.PubSub.broadcast_from(Pluteus.PubSub, self(), tab(connection), :pause)
  end

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket) do
      Phoenix.PubSub.subscribe(Pluteus.PubSub, topic(session["principal_id"]))
      Phoenix.PubSub.subscribe(Pluteus.PubSub, tab(socket.transport_pid))
      :ok = Presentation.subscribe()
    end

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:principal_id, session["principal_id"])
     |> assign(:device_id, session["device_id"])
     |> assign(:device_revoked, session["device_revoked"])
     |> assign(:playing?, false)
     |> assign(:queue_open?, false)
     |> assign(:offering, nil)
     |> assign(:offer_seconds, nil)
     |> assign(:moved, 0)
     |> assign(:speed, Preferences.held(session["principal_id"], "playback_speed"))
     |> attach_hook(:sounding, :after_render, &told/1)
     |> showing(), layout: false}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div id="player">
      <%!-- A LiveView of its own keeps its own flash, which the layout's notices, drawn from
            the surface's, never see. --%>
      <.flash id="transport-error" kind={:error} flash={@flash} />
      <.flash id="transport-playback" kind={:playback} flash={@flash} />

      <.revoked :if={@device_revoked} device={@device_revoked} />

      <Transport.bar
        :if={@showing}
        showing={@showing}
        cover={@cover}
        moved={@moved}
        speed={@speed}
        playing?={@playing?}
        queue_open?={@queue_open?}
        offering={@offering}
        offer_seconds={@offer_seconds}
      />
    </div>
    """
  end

  # A revoked enrolment plays nothing and records no position.
  attr :device, :string, required: true

  defp revoked(assigns) do
    ~H"""
    <p
      id="device-revoked"
      class={[
        "px-4 py-2 text-body-sm text-on-surface-muted",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      This browser was enrolled as {@device} and that enrolment is revoked, so nothing
      plays here and no position is recorded. Enrol it again from your devices.
    </p>
    """
  end

  @impl Phoenix.LiveView
  def handle_event("transport-play", _params, socket) do
    {:noreply, assign(socket, :playing?, not socket.assigns.playing?)}
  end

  # Speed is the principal's preference (§12.3). A value the registry does not offer raises.
  def handle_event("transport-speed", %{"speed" => speed}, socket) do
    {:ok, _held} = Preferences.set(socket.assigns.principal_id, "playback_speed", speed)

    {:noreply, assign(socket, :speed, speed)}
  end

  def handle_event("transport-queue", _params, socket) do
    {:noreply, assign(socket, :queue_open?, not socket.assigns.queue_open?)}
  end

  def handle_event("transport-next", _params, socket) do
    {:noreply, jumped(socket, socket.assigns.showing.index + 1)}
  end

  def handle_event("transport-previous", _params, socket) do
    {:noreply, jumped(socket, socket.assigns.showing.index - 1)}
  end

  def handle_event("transport-jump", %{"index" => index}, socket) do
    {:noreply, jumped(socket, String.to_integer(index))}
  end

  # §13.1. The bar is not re-rendered for a report, since the element holds the position
  # while something plays.
  def handle_event("transport-position", %{"res" => res_id, "position_ms" => position}, socket) do
    reported(socket, res_id, position)
    reached(socket, position)

    {:noreply, socket}
  end

  # §12.4's offer. The queue is untouched until the interval runs out or it is taken.
  def handle_event("transport-finished", %{"res" => res_id, "still" => still?}, socket) do
    at = finished_at(socket)

    reported(socket, res_id, at)
    reached(socket, at)

    {:noreply, socket |> assign(:playing?, false) |> showing() |> offer(still?)}
  end

  # Taking the offer is the only path on which audio begins at the end of an entry. When
  # the interval runs out, the queue advances and stays paused.
  def handle_event("transport-offer-take", _params, socket) do
    advanced = socket |> cancel_offer() |> then(&jumped(&1, &1.assigns.showing.index + 1))

    {:noreply, assign(advanced, :playing?, true)}
  end

  def handle_event("transport-offer-cancel", _params, socket) do
    {:noreply, cancel_offer(socket)}
  end

  # The element could not start. `why` is the element's reason.
  def handle_event("transport-refused", %{"why" => why}, socket) do
    {:noreply,
     socket
     |> assign(:playing?, false)
     |> put_flash(:playback, "This browser would not start playing: #{why}")}
  end

  @impl Phoenix.LiveView
  def handle_info(:queue_moved, socket) do
    {:noreply, socket |> assign(:playing?, true) |> showing()}
  end

  # Moves the position the element is told to be at; the hook seeks it there. With nothing
  # carried, there is nothing to seek.
  def handle_info({:seek, _position_ms}, %{assigns: %{showing: nil}} = socket),
    do: {:noreply, socket}

  def handle_info({:seek, position_ms}, socket) do
    {:noreply,
     socket
     |> assign(:playing?, true)
     |> assign(:showing, %{socket.assigns.showing | position_ms: position_ms})
     |> moved()}
  end

  def handle_info(:sounding?, socket) do
    {:noreply, tell(socket, sounding(socket.assigns))}
  end

  def handle_info(:pause, socket) do
    {:noreply, assign(socket, :playing?, false)}
  end

  # Every picture attempt is announced to every bar; only this bar's own thumbnail changes
  # what it draws.
  def handle_info({:presentation, subject}, %{assigns: %{cover: %{subject: subject}}} = socket),
    do: {:noreply, covered(socket)}

  def handle_info({:presentation, _another}, socket), do: {:noreply, socket}

  def handle_info(:offer_tick, %{assigns: %{offering: nil}} = socket), do: {:noreply, socket}

  def handle_info(:offer_tick, %{assigns: %{offer_seconds: 1}} = socket) do
    {:noreply, socket |> cancel_offer() |> then(&jumped(&1, &1.assigns.showing.index + 1))}
  end

  def handle_info(:offer_tick, socket) do
    {:noreply, socket |> assign(:offer_seconds, socket.assigns.offer_seconds - 1) |> tick_offer()}
  end

  # After every render. Tells the tab what is sounding when that changes.
  defp told(socket) do
    now = sounding(socket.assigns)

    if connected?(socket) and Map.get(socket.private, :told, :untold) != now,
      do: tell(socket, now),
      else: socket
  end

  defp tell(socket, now) do
    Phoenix.PubSub.broadcast_from(
      Pluteus.PubSub,
      self(),
      tab(socket.transport_pid),
      {:sounding, now}
    )

    put_private(socket, :told, now)
  end

  defp sounding(%{playing?: false}), do: nil
  defp sounding(%{playing?: true, showing: nil}), do: nil
  defp sounding(%{playing?: true, showing: %{res_id: res_id}}), do: res_id

  defp showing(socket) do
    socket
    |> assign(:showing, Playback.current(socket.assigns.principal_id, socket.assigns.profile))
    |> covered()
    |> moved()
  end

  # The thumbnail of what is playing, at the width the bar draws it.
  defp covered(%{assigns: %{showing: nil}} = socket), do: assign(socket, :cover, nil)

  defp covered(%{assigns: %{showing: showing}} = socket),
    do: assign(socket, :cover, Pictures.of([{:cover, showing.cover}], "image-320")[:cover])

  # While something plays, the element holds the position, and reports from it do not
  # update the position rendered here. The element follows `moved`, the count of times this
  # LiveView has moved it (an entry taken up, a chapter pressed). Other renders leave it
  # where it is.
  defp moved(socket), do: update(socket, :moved, &(&1 + 1))

  # The queue may have changed on another device between a render and a press. No
  # catch-all: a refusal added later raises.
  defp jumped(socket, index) do
    case Playback.jump(socket.assigns.principal_id, socket.assigns.device_id, index) do
      :ok ->
        showing(socket)

      {:error, :no_queue} ->
        showing(socket)

      {:error, :current_outside_queue} ->
        socket
        |> put_flash(:error, "That is no longer an entry of the queue.")
        |> showing()
    end
  end

  # §13.2's refusals are returned as the outcome. Without an enrolment there is no device id,
  # and nothing is recorded.
  defp reached(%{assigns: %{device_id: nil}}, _position), do: :no_device

  defp reached(socket, position) do
    Consumption.reached(socket.assigns.principal_id, position, socket.assigns.device_id)
  end

  defp reported(%{assigns: %{device_id: nil}}, _res_id, _position), do: :no_device

  defp reported(socket, res_id, position) do
    Events.report_position(%{
      principal_id: socket.assigns.principal_id,
      device_id: socket.assigns.device_id,
      res_id: res_id,
      position: position,
      unit: :millisecond,
      reported_at: DateTime.utc_now(),
      sequence: System.unique_integer([:monotonic, :positive]),
      playing: false
    })
  end

  # The end of the entry's region where it has one, and of the whole otherwise.
  defp finished_at(%{assigns: %{showing: %{playable: {:ok, playable}}}}) do
    case playable do
      %{to_ms: to, from_ms: from} when is_integer(to) -> to - from
      %{parts: parts} -> parts |> Enum.map(&(&1.duration_ms || 0)) |> Enum.sum()
    end
  end

  # Only where a next member exists and this principal has not turned it off.
  defp offer(socket, still?) do
    principal = socket.assigns.principal_id

    with true <- NextMember.wanted?(principal),
         %{} = next <- Playback.next_after(socket.assigns.showing) do
      socket
      |> assign(:offering, next)
      |> assign(:offer_seconds, NextMember.seconds(principal, still?))
      |> tick_offer()
    else
      _nothing_to_offer -> cancel_offer(socket)
    end
  end

  defp tick_offer(%{assigns: %{offer_seconds: nil}} = socket), do: socket

  defp tick_offer(socket) do
    Process.send_after(self(), :offer_tick, 1_000)

    socket
  end

  defp cancel_offer(socket) do
    socket |> assign(:offering, nil) |> assign(:offer_seconds, nil)
  end
end
