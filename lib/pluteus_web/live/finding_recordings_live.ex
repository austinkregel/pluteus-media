defmodule PluteusWeb.FindingRecordingsLive do
  @moduledoc "Recordings that do not play to their end, by folder, and what may be done about them."

  use PluteusWeb, :surface

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Findings.Recordings
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Operations
  alias Pluteus.Playback
  alias PluteusWeb.Causes
  alias PluteusWeb.Chrome
  alias PluteusWeb.Clock
  alias PluteusWeb.Findings.Acts
  alias PluteusWeb.Interface
  alias PluteusWeb.OneByOne
  alias PluteusWeb.Performance.Charts
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Standing
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.TransportLive
  alias PluteusWeb.Words

  @short "recording_cut_short"
  @unwritten "recording_partly_unwritten"
  @misplaced "recording_sound_misplaced"
  @kinds [@short, @unwritten, @misplaced]

  @shown 20
  @more 20
  @most_shown 500
  @again_shown 8
  @most_opened 50
  @look_gap_ms 1_000

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket), do: :ok = Operations.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Damaged recordings · Findings")
     |> assign(:profile, profile)
     |> assign(:device_id, session["device_id"])
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:reading_hours, Operations.reading_hours())
     |> assign(opened: MapSet.new(), pending: nil, notice: nil, announcement: "", look: :idle)}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket) do
    shown = Map.new(@kinds, &{&1, shown!(params, &1, @shown)})

    {:noreply,
     socket
     |> assign(shown: shown, again_shown: shown!(params, "again", @again_shown))
     |> gathered()}
  end

  defp shown!(params, name, default) do
    case params |> Map.get(name, "#{default}") |> Integer.parse() do
      {count, ""} when count in 1..@most_shown ->
        count

      _other ->
        raise Plug.BadRequestError,
          message: "#{name} must be a whole number from 1 to #{@most_shown}"
    end
  end

  defp gathered(%{assigns: assigns} = socket) do
    summary = Recordings.summary()

    folders =
      for kind <- @kinds,
          is_map_key(summary.kinds, kind),
          into: %{},
          do: {kind, Recordings.folders(kind, limit: assigns.shown[kind])}

    listed =
      for {kind, held} <- folders,
          folder <- held,
          folder.count == 1 or MapSet.member?(assigns.opened, {kind, folder.key}),
          do: {kind, folder.key}

    assign(socket,
      now: DateTime.utc_now(),
      findings: Chrome.outstanding(),
      summary: summary,
      folders: folders,
      recordings: Recordings.recordings(listed, assigns.profile, limit: @most_opened),
      checks: Assets.checks(),
      again: Recordings.played_again(assigns.profile, limit: assigns.again_shown)
    )
  end

  @impl Phoenix.LiveView
  def handle_event("open", %{"kind" => kind, "key" => key}, socket) do
    folder = {kind, key}

    {:noreply,
     socket
     |> update(:opened, fn opened ->
       if MapSet.member?(opened, folder),
         do: MapSet.delete(opened, folder),
         else: MapSet.put(opened, folder)
     end)
     |> gathered()}
  end

  def handle_event("play", %{"finding" => id}, socket),
    do: {:noreply, played(socket, recording(socket, id))}

  def handle_event(act, _params, %{assigns: %{pending: %{}}} = socket)
      when act in ["set-aside", "play-again"],
      do: {:noreply, socket}

  def handle_event("set-aside", params, socket),
    do: {:noreply, begun(socket, :set_aside, target(socket, params))}

  def handle_event("play-again", params, socket),
    do: {:noreply, begun(socket, :play_through, target(socket, params))}

  defp recording(socket, id) do
    socket.assigns.recordings
    |> Map.values()
    |> Enum.concat()
    |> Enum.find(&(&1.finding.id == id))
  end

  defp played(%{assigns: %{device_id: nil}} = socket, _row),
    do: put_flash(socket, :error, "Not enrolled")

  defp played(%{assigns: assigns} = socket, %{playable?: true} = row) do
    :ok = Playback.play_copy(assigns.principal_id, assigns.device_id, row.manifestation_id)
    :ok = TransportLive.announce(assigns.principal_id)
    socket
  end

  defp played(socket, nil), do: told(socket, {:error, Acts.none_left()})
  defp played(socket, _unplayable), do: told(socket, {:error, "No longer held"})

  defp told(socket, {:ok, notice}) do
    socket
    |> assign(notice: notice, announcement: notice.said)
    |> OneByOne.focus_done()
  end

  defp told(socket, {:error, said}),
    do: socket |> assign(notice: nil, announcement: "") |> put_flash(:error, said)

  defp begun(socket, _act, nil), do: socket |> told({:error, Acts.none_left()}) |> gathered()

  defp begun(socket, act, {targets, count}) do
    principal = socket.assigns.principal_id

    socket
    |> assign(pending: %{act: act, count: count}, notice: nil)
    |> assign(:announcement, pending_said(act, count))
    |> start_async(:act, fn -> Actor.as(principal, fn -> act(act, targets, principal) end) end)
  end

  defp act(:play_through, targets, principal), do: Recordings.play_again(targets, principal)

  defp act(:set_aside, targets, principal),
    do: %{asked: Enum.sum_by(targets, &Findings.set_aside(&1, principal)), left: 0}

  defp target(socket, %{"finding" => id}),
    do: if(recording(socket, id), do: {[{:findings, [id]}], 1})

  defp target(socket, %{"kind" => kind, "key" => key}) when kind in @kinds do
    case Enum.find(Map.get(socket.assigns.folders, kind, []), &(&1.key == key)) do
      %{count: count} -> {[{:group, kind, key}], count}
      nil -> nil
    end
  end

  defp target(socket, %{"kind" => kind}) when kind in @kinds do
    case socket.assigns.summary.kinds do
      %{^kind => %{count: count}} -> {[{:kind, kind}], count}
      %{} -> nil
    end
  end

  defp target(socket, params) when not is_map_key(params, "kind") do
    case socket.assigns.summary.open do
      0 -> nil
      open -> {Enum.map(@kinds, &{:kind, &1}), open}
    end
  end

  @impl Phoenix.LiveView
  def handle_async(:act, {:ok, outcome}, %{assigns: %{pending: pending}} = socket) do
    {:noreply,
     socket |> assign(:pending, nil) |> told(acted_said(pending, outcome)) |> gathered()}
  end

  def handle_async(:act, {:exit, reason}, %{assigns: %{pending: pending}} = socket) do
    cause = reason |> banner() |> Causes.of() |> Causes.said()

    {:noreply,
     socket
     |> assign(:pending, nil)
     |> told({:error, "#{undone_said(pending.act)} · #{cause}"})
     |> gathered()}
  end

  defp banner({%{__exception__: true} = error, _trace}),
    do: Exception.format_banner(:error, error)

  defp banner(reason), do: Exception.format_exit(reason)

  @impl Phoenix.LiveView
  def handle_info(:operations_changed, %{assigns: %{look: :idle, again: %{waiting: waiting}}} = s)
      when waiting > 0 do
    Process.send_after(self(), :look, @look_gap_ms)
    {:noreply, assign(s, :look, :due)}
  end

  def handle_info(:operations_changed, socket), do: {:noreply, socket}

  def handle_info(:look, %{assigns: %{again: before}} = socket) do
    socket = socket |> assign(:look, :idle) |> gathered()
    after_it = socket.assigns.again

    if Map.take(before, [:whole, :damaged]) == Map.take(after_it, [:whole, :damaged]),
      do: {:noreply, socket},
      else: {:noreply, assign(socket, :announcement, again_said(after_it))}
  end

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
      page="findings"
    >
      <Layouts.flash_group flash={@flash} />
      <div id="recordings" class="mx-auto flex max-w-[70rem] flex-col gap-6 px-4 py-6 sm:px-6">
        <Charts.heading
          id="recordings"
          trail={[{"Findings", ~p"/findings"}]}
          title="Damaged recordings"
        >
          <:facts>
            <span id="recordings-open">{open_said(@summary.open)}</span>
            <span :if={@summary.latest_at} id="recordings-latest">
              Latest found {Clock.at(@summary.latest_at, @now)}
            </span>
            <span :if={@summary.unplayed > 0} id="recordings-unplayed">
              {Figures.count(@summary.unplayed)} not yet played through
            </span>
            <span id="recordings-checks">{checks_said(@checks)}</span>
          </:facts>
          <:actions>
            <.button
              :if={@summary.open > 0}
              type="button"
              id="recordings-play-again"
              phx-click="play-again"
              disabled={@pending != nil}
            >
              Play all through again
            </.button>
          </:actions>
        </Charts.heading>

        <OneByOne.pending
          id="recordings-pending"
          said={@pending && pending_said(@pending.act, @pending.count)}
        />
        <OneByOne.done notice={@notice} />

        <.again
          :if={told?(@again)}
          again={@again}
          more={more(@shown, @again_shown, "again")}
          hours={@reading_hours}
        />

        <p
          :if={@summary.open == 0}
          id="recordings-none"
          class={[Charts.ground(), "px-4 py-6 text-body-sm text-on-surface-muted"]}
        >
          None
        </p>

        <div class="grid items-start gap-6 lg:grid-cols-2">
          <.kind
            :for={{kind, folders} <- in_order(@folders)}
            kind={kind}
            count={@summary.kinds[kind].count}
            of={@summary.kinds[kind].folders}
            folders={folders}
            recordings={@recordings}
            opened={@opened}
            pending?={@pending != nil}
            more={more(@shown, @again_shown, kind)}
          />
        </div>
      </div>
    </Chrome.shell>
    """
  end

  defp in_order(folders), do: for(kind <- @kinds, held = folders[kind], do: {kind, held})

  defp more(shown, again, "again"), do: at(shown, further(again))
  defp more(shown, again, kind), do: shown |> Map.update!(kind, &further/1) |> at(again)

  defp further(count), do: min(count + @more, @most_shown)

  defp at(shown, again) do
    asked = Map.reject(shown, fn {_kind, count} -> count == @shown end)
    asked = if again == @again_shown, do: asked, else: Map.put(asked, "again", again)

    ~p"/findings/recordings?#{asked}"
  end

  defp told?(%{waiting: 0, whole: 0, damaged: 0}), do: false
  defp told?(_again), do: true

  attr :again, :map, required: true
  attr :more, :string, required: true
  attr :hours, :map, required: true

  defp again(assigns) do
    assigns =
      assign(assigns, :all, assigns.again.waiting + assigns.again.whole + assigns.again.damaged)

    ~H"""
    <Charts.card id="recordings-again" title="Played through again" said={again_said(@again)}>
      <ul>
        <li
          :for={row <- @again.rows}
          id={"again-#{row.id}"}
          class={["flex items-center justify-between gap-4 px-4 py-2 first:border-t-0", ruled()]}
        >
          <span class="flex min-w-0 flex-col">
            <.link
              :if={row.work_id}
              id={"again-#{row.id}-open"}
              navigate={~p"/works/#{row.work_id}"}
              class={title_link()}
            >
              <.named row={row} />
            </.link>
            <.named :if={!row.work_id} row={row} />
          </span>
          <span
            id={"again-#{row.id}-outcome"}
            class="shrink-0 text-end text-body-sm tabular-nums text-on-surface-strong"
          >
            {outcome_said(row)}
          </span>
        </li>
      </ul>
      <p
        :if={@again.waiting > 0 and @hours.from != @hours.until}
        id="recordings-again-hours"
        class={["px-4 py-2 text-body-sm text-on-surface-muted", ruled()]}
      >
        Library files played through {Clock.hours(@hours)}
      </p>
      <Charts.shown
        :if={@all > length(@again.rows)}
        id="recordings-again-list"
        shown={length(@again.rows)}
        of={@all}
        more={@more}
        class="px-4"
      />
    </Charts.card>
    """
  end

  attr :kind, :string, required: true
  attr :count, :integer, required: true
  attr :of, :integer, required: true
  attr :folders, :list, required: true
  attr :recordings, :map, required: true
  attr :opened, :any, required: true
  attr :pending?, :boolean, required: true
  attr :more, :string, required: true

  defp kind(assigns) do
    words = FindingWords.of(%Finding{kind: assigns.kind, stage: :play})
    wide? = assigns.kind == @short

    assigns = assign(assigns, words: words, wide?: wide?, columns: columns(wide?))

    ~H"""
    <Charts.card
      id={@kind}
      title={@words.title}
      said={"#{Figures.count(@count)} · #{Words.lowercased(@words.remedy)}"}
      class={@wide? && "lg:col-span-2"}
    >
      <:actions>
        <div class="flex flex-wrap gap-2">
          <.button
            type="button"
            id={"#{@kind}-set-aside"}
            phx-click="set-aside"
            phx-value-kind={@kind}
            disabled={@pending?}
            aria-label={"Set all aside, #{@words.title}"}
          >
            Set all aside
          </.button>
          <.button
            type="button"
            id={"#{@kind}-play-again"}
            phx-click="play-again"
            phx-value-kind={@kind}
            disabled={@pending?}
            aria-label={"Play all through again, #{@words.title}"}
          >
            Play all through again
          </.button>
        </div>
      </:actions>

      <div
        aria-hidden="true"
        class={["px-4 py-2 text-caption text-on-surface-muted max-md:hidden", @columns]}
      >
        <span>Recording</span>
        <span :if={@wide?}>Sound</span>
        <span class="text-end">Plays</span>
        <span class="flex">
          <span class="min-w-control-height"></span><span class="min-w-control-height"></span>
        </span>
      </div>

      <ul id={"#{@kind}-list"}>
        <li :for={folder <- @folders} class={["max-md:first:border-t-0", ruled()]}>
          <.recording
            :for={row <- Map.get(@recordings, {@kind, folder.key}, [])}
            :if={folder.count == 1}
            row={row}
            columns={@columns}
            wide?={@wide?}
            pending?={@pending?}
          />
          <.folder
            :if={folder.count > 1}
            kind={@kind}
            folder={folder}
            columns={@columns}
            wide?={@wide?}
            pending?={@pending?}
            open?={MapSet.member?(@opened, {@kind, folder.key})}
            rows={Map.get(@recordings, {@kind, folder.key}, [])}
          />
        </li>
      </ul>

      <Charts.shown
        :if={@of > length(@folders)}
        id={"#{@kind}-list"}
        shown={length(@folders)}
        of={@of}
        more={@more}
        class="px-4"
      />
    </Charts.card>
    """
  end

  defp columns(true) do
    "grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 " <>
      "md:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_8rem_auto]"
  end

  defp columns(false) do
    "grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 " <>
      "md:grid-cols-[minmax(0,1fr)_auto_auto]"
  end

  attr :kind, :string, required: true
  attr :folder, :map, required: true
  attr :columns, :string, required: true
  attr :wide?, :boolean, required: true
  attr :pending?, :boolean, required: true
  attr :open?, :boolean, required: true
  attr :rows, :list, required: true

  defp folder(assigns) do
    {within, name} = placed(assigns.folder)

    assigns =
      assign(assigns,
        id: "folder-#{assigns.kind}-#{assigns.folder.key}",
        within: within,
        name: name
      )

    ~H"""
    <div id={@id} class={["px-4 py-2", @columns]}>
      <span class="flex min-w-0 flex-col">
        <span id={"#{@id}-name"} class="break-words text-body-sm text-on-surface-strong">
          <bdi>{@name}</bdi>
        </span>
        <span class="break-words text-caption text-on-surface-muted">
          <span :if={@within}><bdi>{@within}</bdi> ·</span> {Figures.count(@folder.count)} recordings
        </span>
      </span>
      <.plays
        id={@id}
        share={@folder.plays && elem(@folder.plays, 0)}
        said={range_said(@kind, @folder)}
        under={folder_under(@kind)}
        wide?={@wide?}
      />
      <span class="flex justify-end max-md:col-start-2 max-md:row-start-1">
        <button
          type="button"
          id={"#{@id}-toggle"}
          phx-click="open"
          phx-value-kind={@kind}
          phx-value-key={@folder.key}
          aria-expanded={to_string(@open?)}
          aria-controls={"#{@id}-recordings"}
          aria-label={"Recordings in #{Words.isolated(@name)}"}
          class={mark()}
        >
          <.icon name={if @open?, do: "hero-chevron-up-micro", else: "hero-chevron-down-micro"} />
        </button>
        <.menu
          id={@id}
          name={@name}
          target={%{"kind" => @kind, "key" => @folder.key}}
          replay?={true}
          pending?={@pending?}
        />
      </span>
    </div>
    <div id={"#{@id}-recordings"} hidden={!@open?} class="bg-surface-subtle">
      <ul :if={@open?} aria-label={"Recordings in #{Words.isolated(@name)}"}>
        <li :for={row <- @rows} class={ruled()}>
          <.recording row={row} columns={@columns} wide?={@wide?} pending?={@pending?} />
        </li>
        <li
          :if={@folder.count > length(@rows)}
          class={["flex items-center justify-between gap-4 px-4 py-2 text-body-sm", ruled()]}
        >
          <span class="tabular-nums text-on-surface-muted">
            {Figures.count(length(@rows))} of {Figures.count(@folder.count)}
          </span>
          <.button
            id={"#{@id}-all"}
            navigate={~p"/findings/kinds/#{@kind}?#{%{group: @folder.key}}"}
          >
            Show all
          </.button>
        </li>
      </ul>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :columns, :string, required: true
  attr :wide?, :boolean, required: true
  attr :pending?, :boolean, required: true

  defp recording(assigns) do
    assigns =
      assign(assigns, id: "recording-#{assigns.row.finding.id}", name: name(assigns.row))

    ~H"""
    <div id={@id} class={["px-4 py-2", @columns]}>
      <span class="flex min-w-0 flex-col items-start">
        <.link
          id={"#{@id}-open"}
          navigate={~p"/findings/kinds/#{@row.finding.kind}?#{%{finding: @row.finding.id}}"}
          class={title_link()}
        >
          <.named row={@row} />
        </.link>
        <.standing id={"#{@id}-standing"} standing={@row.standing} />
      </span>
      <.plays
        id={@id}
        share={share(@row)}
        said={plays_said(@row)}
        under={under(@row)}
        wide?={@wide?}
      />
      <span class="flex justify-end max-md:col-start-2 max-md:row-start-1">
        <button
          :if={@row.playable?}
          type="button"
          id={"#{@id}-play"}
          phx-click="play"
          phx-value-finding={@row.finding.id}
          aria-label={"Play #{Words.isolated(@name)}"}
          title="Play"
          class={mark()}
        >
          <.icon name="hero-play-micro" />
        </button>
        <span :if={!@row.playable?} class="min-w-control-height"></span>
        <.menu
          id={@id}
          name={@name}
          target={%{"finding" => @row.finding.id}}
          replay?={@row.standing in [:held, :unplaced]}
          pending?={@pending?}
        />
      </span>
    </div>
    """
  end

  attr :row, :map, required: true

  defp named(assigns) do
    assigns = assign(assigns, name: name(assigns.row), parts: credited(assigns.row))

    ~H"""
    <span class="max-w-full break-words text-body-sm text-on-surface-strong">
      <bdi>{@name}</bdi>
    </span>
    <span :if={@parts != []} class="max-w-full break-words text-caption text-on-surface-muted">
      <span :for={{part, index} <- Enum.with_index(@parts)}>
        <span :if={index > 0}>·</span>
        <bdi>{part}</bdi>
      </span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :standing, :atom, required: true

  defp standing(%{standing: :held} = assigns), do: ~H""

  defp standing(%{standing: :missing} = assigns) do
    ~H"""
    <span id={@id} class={[Standing.wash(:warning), "mt-1"]}>Missing</span>
    """
  end

  defp standing(assigns) do
    ~H"""
    <span id={@id} class={Standing.quiet()}>{standing_said(@standing)}</span>
    """
  end

  defp standing_said(:unplaced), do: "Not placed"
  defp standing_said(:recycled), do: "In the recycle bin"
  defp standing_said(:gone), do: "No longer held"

  attr :id, :string, required: true
  attr :share, :float, default: nil
  attr :said, :string, required: true
  attr :under, :any, default: nil
  attr :wide?, :boolean, required: true

  defp plays(assigns) do
    ~H"""
    <span class="flex items-center gap-3 max-md:col-span-2 md:contents">
      <span :if={@wide?} class={["min-w-0 grow", !@share && "max-md:hidden"]}>
        <span :if={@share} id={"#{@id}-bar"} aria-hidden="true" class="flex h-2 w-full gap-0.5">
          <span
            :if={@share > 0}
            class="block h-full min-w-0.5 rounded-sm bg-chart-other forced-color-adjust-none"
            style={Figures.width(@share, 1)}
          >
          </span>
          <span class={[
            "block h-full min-w-0 grow rounded-sm",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}>
          </span>
        </span>
      </span>
      <span class="flex flex-col text-body-sm tabular-nums text-on-surface-strong md:items-end md:text-end">
        <span id={"#{@id}-plays"}><span class="sr-only">Plays</span> <bdi>{@said}</bdi></span>
        <span :if={@under} id={"#{@id}-under"} class="text-caption text-on-surface-muted">
          <bdi>{@under}</bdi>
        </span>
      </span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :target, :map, required: true
  attr :replay?, :boolean, required: true
  attr :pending?, :boolean, required: true

  defp menu(assigns) do
    ~H"""
    <details
      id={"#{@id}-menu"}
      data-overlay
      phx-mounted={JS.ignore_attributes("open")}
      phx-click-away={JS.remove_attribute("open")}
      class="relative"
    >
      <summary
        id={"#{@id}-menu-summary"}
        aria-label={"More for #{Words.isolated(@name)}"}
        title="More"
        class={[mark(), "cursor-pointer list-none [&::-webkit-details-marker]:hidden"]}
      >
        <.icon name="hero-bars-3-micro" />
      </summary>
      <div class={[
        "absolute end-0 top-full z-20 flex w-max flex-col rounded-lg bg-surface-overlay p-1",
        "border-[length:var(--sys-border-width-hairline)] border-border-component",
        "shadow-[0_1.5rem_3rem_-0.75rem_rgba(0,0,0,0.55)]"
      ]}>
        <button
          :if={@replay?}
          type="button"
          id={"#{@id}-play-again"}
          phx-click={chosen("play-again", @target, "#{@id}-menu")}
          disabled={@pending?}
          class={item()}
        >
          Play through again
        </button>
        <button
          type="button"
          id={"#{@id}-set-aside"}
          phx-click={chosen("set-aside", @target, "#{@id}-menu")}
          disabled={@pending?}
          class={item()}
        >
          Set aside
        </button>
      </div>
    </details>
    """
  end

  defp chosen(event, target, menu),
    do: event |> JS.push(value: target) |> JS.remove_attribute("open", to: "##{menu}")

  defp item do
    "flex min-h-control-height items-center rounded-md px-3 text-start text-body-sm " <>
      "text-on-surface-strong hover:bg-fill-subtle-strong " <>
      "disabled:opacity-50 disabled:pointer-events-none"
  end

  defp mark do
    "inline-flex min-h-control-height min-w-control-height shrink-0 items-center justify-center " <>
      "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong hover:text-on-surface-strong"
  end

  defp title_link do
    "flex min-h-control-height min-w-0 max-w-full flex-col items-start justify-center " <>
      "hover:underline"
  end

  defp ruled, do: "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  defp name(%{title: title}) when is_binary(title), do: title
  defp name(%{file: file}) when is_binary(file), do: file
  defp name(%{title: nil, file: nil}), do: "Unnamed recording"

  defp credited(%{artists: [], album: nil} = row) do
    case {row.library, row.folder} do
      {nil, nil} -> []
      {library, folder} when folder in [nil, "."] -> [library || "Inbox"]
      {library, folder} -> ["#{library || "Inbox"}/#{folder}"]
    end
  end

  defp credited(%{artists: artists, album: album}),
    do: Enum.reject([if(artists != [], do: Words.listed(artists)), album], &is_nil/1)

  defp placed(%{cause: :inbox}), do: {nil, "Inbox"}
  defp placed(%{cause: :library, value: library}), do: {nil, library}
  defp placed(%{cause: :unread}), do: {nil, "No longer held"}

  defp placed(%{cause: :folder, value: folder}) do
    case Path.split(folder) do
      [only] -> {nil, only}
      segments -> {segments |> Enum.drop(-1) |> Path.join(), List.last(segments)}
    end
  end

  defp share(%{stated_ms: stated, played_ms: plays, finding: %{kind: @short}})
       when is_integer(stated) and stated > 0,
       do: plays / stated

  defp share(_row), do: nil

  defp plays_said(%{finding: %{kind: @misplaced}, played_ms: 0}), do: "Nothing"

  defp plays_said(%{finding: %{kind: @short}, played_ms: plays, stated_ms: stated})
       when is_integer(stated),
       do: "#{Medium.clock(plays)} of #{Medium.clock(stated)}"

  defp plays_said(%{played_ms: plays}), do: Medium.clock(plays)

  defp under(%{finding: %{kind: @short}, stated_ms: nil}), do: "Length unknown"

  defp under(%{finding: %{kind: @misplaced}, sound_ms: sound}) when is_integer(sound),
    do: "Sound intact · #{Medium.clock(sound)}"

  defp under(%{finding: %{kind: @unwritten, detail: %{"bytes" => bytes}}, gaps: gaps}) do
    empty = Figures.share(bytes["empty"], bytes["size"])
    Enum.join(["Length unknown", "#{empty} empty#{gaps_said(gaps)}"], " · ")
  end

  defp under(_row), do: nil

  defp gaps_said([]), do: ""
  defp gaps_said(gaps), do: " " <> Words.listed(Enum.map(gaps, &gap_said/1))

  defp gap_said(:start), do: "at the start"
  defp gap_said(:within), do: "partway"
  defp gap_said(:end), do: "at the end"

  defp folder_under(@misplaced), do: "Sound intact"
  defp folder_under(_kind), do: nil

  defp range_said(@short, %{plays: {least, most}}),
    do: ranged(Figures.share(least, 1), Figures.share(most, 1), &String.trim_trailing(&1, "%"))

  defp range_said(@misplaced, %{played_ms: {_least, 0}}), do: "Nothing"

  defp range_said(_kind, %{played_ms: {least, most}}),
    do: ranged(Medium.clock(least), Medium.clock(most), & &1)

  defp ranged(same, same, _shortened), do: same
  defp ranged(least, most, shortened), do: "#{shortened.(least)}–#{most}"

  defp open_said(0), do: "None open"
  defp open_said(count), do: "#{Figures.count(count)} open"

  defp checks_said(%{checked: 0}), do: "No files checked"

  defp checks_said(%{checked: checked, changed: 0, unreadable: 0}),
    do: "#{Figures.counted(checked, "file", "files")} checked · none changed"

  defp checks_said(%{checked: checked, changed: changed, unreadable: unreadable}) do
    found =
      for {count, what} <- [{changed, "changed"}, {unreadable, "unreadable"}],
          count > 0,
          do: "#{Figures.count(count)} #{what}"

    Enum.join(["#{Figures.counted(checked, "file", "files")} checked" | found], " · ")
  end

  defp pending_said(:set_aside, count), do: "Setting #{Figures.count(count)} aside"
  defp pending_said(:play_through, count), do: "Queueing #{Figures.count(count)}"

  defp acted_said(_pending, %{asked: 0, left: 0}), do: {:error, Acts.none_left()}

  defp acted_said(%{act: act, count: count}, %{asked: asked, left: left}) do
    beyond = max(count - asked - left, 0)

    said =
      [
        if(asked > 0, do: Acts.counted(act, asked), else: undone_said(act)),
        if(left > 0, do: "#{Figures.count(left)} missing or in the recycle bin"),
        if(beyond > 0, do: "#{Figures.count(beyond)} already decided")
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

    if asked > 0, do: {:ok, Acts.notice(act, said)}, else: {:error, said}
  end

  defp undone_said(:set_aside), do: "Not set aside"
  defp undone_said(:play_through), do: "Not queued"

  defp again_said(%{waiting: waiting, whole: whole, damaged: damaged}) do
    [
      {waiting, "waiting"},
      {whole, if(whole == 1, do: "plays to the end", else: "play to the end")},
      {damaged, "still damaged"}
    ]
    |> Enum.filter(fn {count, _what} -> count > 0 end)
    |> Enum.map_join(" · ", fn {count, what} -> "#{Figures.count(count)} #{what}" end)
  end

  defp outcome_said(%{outcome: :waiting}), do: "Waiting"

  defp outcome_said(%{outcome: :whole, played_ms: plays}),
    do: "Plays to the end · #{Medium.clock(plays)}"

  defp outcome_said(%{outcome: :damaged, played_ms: plays}),
    do: "Still damaged · plays #{Medium.clock(plays)}"
end
