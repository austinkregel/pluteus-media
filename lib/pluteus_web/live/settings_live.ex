defmodule PluteusWeb.SettingsLive do
  @moduledoc "What the deployment is configured with and doing, for an Administrator, with passes to run now."

  use PluteusWeb, :surface

  alias Pluteus.Catalog.Profile
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.Passes

  @reread_gap_ms Application.compile_env!(:pluteus, [__MODULE__, :reread_gap_ms])

  @ingest_states [
    {"To read", [:recorded, :stored]},
    {"Read", [:identified]},
    {"Placed", [:placed]}
  ]

  @stages %{
    acquire: "Acquire",
    examine: "Examine",
    identify: "Identify",
    place: "Place",
    play: "Play-through",
    normalize: "Normalise",
    analyse: "Analysis",
    purge: "Purge",
    credit: "Credits",
    corpus: "Reference data",
    match: "Matching"
  }

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    %Principal{role: "administrator"} = Principals.get_principal(socket.assigns.principal_id)

    if connected?(socket), do: Operations.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Settings")
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:sign_in, Operations.sign_in())
     |> assign(:asked, %{})
     |> assign(:reread, :idle)
     |> observed()}
  end

  @impl Phoenix.LiveView
  def handle_info(:operations_changed, %{assigns: %{reread: :due}} = socket),
    do: {:noreply, socket}

  def handle_info(:operations_changed, socket) do
    wait = max(socket.assigns.read_at + @reread_gap_ms - System.monotonic_time(:millisecond), 0)

    if wait == 0,
      do: send(self(), :reread),
      else: Process.send_after(self(), :reread, wait)

    {:noreply, assign(socket, :reread, :due)}
  end

  def handle_info(:reread, socket) do
    {:noreply,
     socket
     |> assign(:reread, :idle)
     |> assign(:findings, Chrome.outstanding())
     |> observed()}
  end

  @impl Phoenix.LiveView
  def handle_event("run", %{"pass" => key}, socket) do
    outcome = Operations.run_now(key)

    {:noreply,
     socket
     |> assign(:asked, Map.put(socket.assigns.asked, key, outcome))
     |> observed()}
  end

  defp observed(socket) do
    now = DateTime.utc_now()

    assign(socket,
      read_at: System.monotonic_time(:millisecond),
      roots: Operations.roots(),
      reading_hours: Operations.reading_hours(),
      places: Operations.places(),
      ingest: Operations.ingest(),
      passes: Operations.passes(now),
      queues: Operations.queues(now),
      corpora: Operations.corpora()
    )
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    assigns =
      assign(assigns,
        ingest_states: @ingest_states,
        walk: Operations.key(Pluteus.Workers.AdoptFromLibrary, %{}),
        acquire: Operations.key(Pluteus.Workers.AcquireFromInbox, %{}),
        identify: Operations.key(Pluteus.Workers.IdentifyAcquisitions, %{}),
        place: Operations.key(Pluteus.Workers.PlaceAcquisitions, %{})
      )

    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@findings}
      socket={@socket}
      transport={@transport}
      page="settings"
    >
      <div id="settings" class="mx-auto max-w-[70rem] px-4 py-10 sm:px-6">
        <Layouts.flash_group flash={@flash} />

        <.header>Settings</.header>

        <.section id="settings-roots" title="Library roots">
          <:actions><.run at="roots" pass={@walk} asked={@asked} /></:actions>
          <p :if={@roots == []} id="settings-roots-none" class="text-body-sm text-on-surface-muted">
            None configured · LIBRARY_ROOTS
          </p>
          <p
            :if={@roots != []}
            id="settings-reading-hours"
            class="mb-3 text-body-sm text-on-surface-muted"
          >
            Whole files read
            <span class="tabular-nums text-on-surface-strong">{hours_said(@reading_hours)}</span>
          </p>
          <article
            :for={root <- @roots}
            id={"settings-root-#{root.name}"}
            class="mb-3 rounded-md bg-surface-raised p-4"
          >
            <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
              <h3 class="text-body-md font-semibold text-on-surface-strong">{root.name}</h3>
              <span class="font-mono text-data text-on-surface-muted">{root.path}</span>
              <span
                id={"settings-root-#{root.name}-mounted"}
                class={
                  if root.mounted?,
                    do: PluteusWeb.Standing.quiet(),
                    else: PluteusWeb.Standing.wash(:warning)
                }
              >
                {if root.mounted?, do: "Mounted", else: "Not mounted · no .pluteus/mount-check"}
              </span>
            </div>
            <dl class="mt-3 flex flex-wrap gap-x-8 gap-y-2 text-body-sm">
              <.fact
                :for={{label, states} <- @ingest_states}
                label={label}
                value={count_of(root.states, states)}
              />
              <.fact label="Missing" value={root.missing} />
              <.fact label="Not fingerprinted" value={root.not_fingerprinted} />
              <.fact
                label="Corruption checks"
                value={
                  if root.corruption_check_days,
                    do: "Every #{root.corruption_check_days} days",
                    else: "Off"
                }
              />
            </dl>
          </article>
        </.section>

        <.section id="settings-ingest" title="Ingest">
          <:actions>
            <.run at="ingest" pass={@identify} asked={@asked} />
            <.run at="ingest" pass={@place} asked={@asked} />
          </:actions>
          <.table
            id="settings-ingest-states"
            rows={[{"Library roots", @ingest.library}, {"Inbox", @ingest.inbox}]}
          >
            <:col :let={{from, _states}} label="From">{from}</:col>
            <:col :let={{_from, states}} :for={{label, which} <- @ingest_states} label={label}>
              <span class="tabular-nums">{count_of(states, which)}</span>
            </:col>
          </.table>
          <div
            id="settings-findings"
            class="mt-4 flex flex-wrap items-baseline gap-x-6 gap-y-2 text-body-sm"
          >
            <span class="text-on-surface-muted">Open findings</span>
            <span :if={@ingest.findings == %{}} class="text-on-surface-strong">None</span>
            <span
              :for={{stage, count} <- Enum.sort(@ingest.findings)}
              id={"settings-findings-#{stage}"}
            >
              <span class="text-on-surface-muted">{stage_name(stage)}</span>
              <span class="tabular-nums text-on-surface-strong">{count}</span>
            </span>
            <.link
              :if={@ingest.findings != %{}}
              navigate={~p"/findings"}
              class="text-on-surface-strong underline"
            >
              Findings
            </.link>
          </div>
        </.section>

        <.section id="settings-inbox" title="Inbox">
          <:actions><.run at="inbox" pass={@acquire} asked={@asked} /></:actions>
          <p class="font-mono text-data text-on-surface-muted">{@places.inbox}</p>
          <p
            :if={@places.held_back == []}
            id="settings-held-back-none"
            class="mt-2 text-body-sm text-on-surface-strong"
          >
            Nothing held back
          </p>
          <ul
            :if={@places.held_back != []}
            id="settings-held-back"
            class="mt-2 flex flex-col gap-1 text-body-sm"
          >
            <li :for={{path, reason} <- @places.held_back} class="flex flex-wrap gap-x-2">
              <span class="font-mono text-data text-on-surface-strong">{path}</span>
              <span class="text-on-surface-muted">· {held_back(reason)}</span>
            </li>
          </ul>
        </.section>

        <.section id="settings-passes" title="Scheduled passes">
          <.table id="settings-passes-table" rows={@passes} row_id={&"settings-pass-#{slug(&1.key)}"}>
            <:col :let={pass} label="Pass">{Passes.said(pass.worker, pass.args)}</:col>
            <:col :let={pass} label="Next">
              <span class="tabular-nums">{next(pass.next_at)}</span>
            </:col>
            <:col :let={pass} label="Last finished">
              <span class="tabular-nums">{finished(pass.last_finished_at)}</span>
            </:col>
            <:col :let={pass} label="Now">{now_doing(pass)}</:col>
            <:col :let={pass} label="Last failure">
              <span :if={pass.last_failure == nil} class="text-on-surface-muted">None</span>
              <span :if={pass.last_failure} class="flex flex-col">
                <span class="tabular-nums text-on-wash-warning">
                  {at(pass.last_failure.at)} · {failure_state(pass.last_failure.state)}
                </span>
                <span
                  class="max-w-[28rem] truncate font-mono text-data text-on-surface-muted"
                  title={pass.last_failure.error}
                >
                  {first_line(pass.last_failure.error)}
                </span>
              </span>
            </:col>
            <:action :let={pass}><.run at="passes" pass={pass.key} asked={@asked} /></:action>
          </.table>
        </.section>

        <.section id="settings-queues" title="Queued work">
          <p :if={@queues == []} id="settings-queues-none" class="text-body-sm text-on-surface-strong">
            Nothing queued
          </p>
          <.table :if={@queues != []} id="settings-queues-table" rows={@queues}>
            <:col :let={queue} label="Work">{Passes.said(queue.worker)}</:col>
            <:col :let={queue} label="Queue">{queue.queue}</:col>
            <:col :let={queue} label="Running">
              <span class="tabular-nums">{queue.running}</span>
            </:col>
            <:col :let={queue} label="Waiting">
              <span class="tabular-nums">{queue.waiting}</span>
            </:col>
            <:col :let={queue} label="Failed this week">
              <span class="tabular-nums">{queue.failed}</span>
            </:col>
          </.table>
        </.section>

        <.section id="settings-corpora" title="Reference data">
          <p class="mb-3 font-mono text-data text-on-surface-muted">{@places.corpora}</p>
          <.table id="settings-corpora-table" rows={@corpora} row_id={&"settings-corpus-#{&1.corpus}"}>
            <:col :let={corpus} label="Corpus">
              {Passes.said(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus.corpus})}
            </:col>
            <:col :let={corpus} label="In use">
              {if corpus.current, do: Date.to_iso8601(corpus.current.stated_on), else: "None imported"}
            </:col>
            <:col :let={corpus} label="Newest">{newest(corpus.newest)}</:col>
            <:action :let={corpus}>
              <.run
                at="corpora"
                pass={Operations.key(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus.corpus})}
                asked={@asked}
              />
            </:action>
          </.table>
        </.section>

        <.section id="settings-storage" title="Storage">
          <.list>
            <:item title="Primary storage">
              <span class="font-mono text-data">{@places.storage}</span>
            </:item>
            <:item title="Inbox"><span class="font-mono text-data">{@places.inbox}</span></:item>
            <:item title="Reference data">
              <span class="font-mono text-data">{@places.corpora}</span>
            </:item>
          </.list>
        </.section>

        <.section id="settings-sign-in" title="Sign-in">
          <.list>
            <:item title="Provider"><span class="font-mono text-data">{@sign_in.issuer}</span></:item>
            <:item title="Client">
              <span class="flex flex-wrap gap-x-2">
                <span>{client_how(@sign_in.how)}</span>
                <span :if={@sign_in.client_id} class="font-mono text-data">
                  · {@sign_in.client_id}
                </span>
              </span>
            </:item>
            <:item title="Session">{@sign_in.session_hours} hours</:item>
          </.list>
        </.section>
      </div>
    </Chrome.shell>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :actions
  slot :inner_block, required: true

  defp section(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-heading"} class="mt-10">
      <div class="mb-3 flex flex-wrap items-center justify-between gap-3">
        <h2 id={"#{@id}-heading"} class="text-body-md font-semibold text-on-surface-strong">
          {@title}
        </h2>
        <div :if={@actions != []} class="flex flex-wrap gap-2">{render_slot(@actions)}</div>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex flex-col">
      <dt class="text-on-surface-muted">{@label}</dt>
      <dd class="tabular-nums text-on-surface-strong">{@value}</dd>
    </div>
    """
  end

  attr :at, :string, required: true
  attr :pass, :string, required: true
  attr :asked, :map, required: true

  defp run(assigns) do
    ~H"""
    <.button
      type="button"
      id={"#{@at}-run-#{slug(@pass)}"}
      phx-click="run"
      phx-value-pass={@pass}
      aria-label={"Run #{pass_name(@pass)} now"}
    >
      {asked(@asked[@pass])}
    </.button>
    """
  end

  defp asked(nil), do: "Run now"
  defp asked(:queued), do: "Queued"
  defp asked(:already_queued), do: "Already queued"

  defp pass_name(key) do
    case String.split(key, ":", parts: 2) do
      ["Pluteus.Workers.AcquireCorpus", "corpus=" <> corpus] ->
        Passes.said(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus})

      [worker] ->
        Passes.said(worker)
    end
  end

  defp slug(key), do: key |> String.replace(~r/[^A-Za-z0-9]+/, "-") |> String.downcase()

  defp count_of(states, which), do: which |> Enum.map(&Map.get(states, &1, 0)) |> Enum.sum()

  defp stage_name(stage), do: Map.fetch!(@stages, stage)

  defp now_doing(%{running: 0, waiting: 0}), do: "Idle"
  defp now_doing(%{running: running, waiting: 0}) when running > 0, do: "Running"
  defp now_doing(%{running: 0, waiting: waiting}), do: "#{waiting} waiting"
  defp now_doing(%{waiting: waiting}), do: "Running · #{waiting} waiting"

  defp failure_state("retryable"), do: "Retrying"
  defp failure_state("discarded"), do: "Gave up"
  defp failure_state("completed"), do: "Then succeeded"
  defp failure_state("executing"), do: "Running again"
  defp failure_state("cancelled"), do: "Cancelled"
  defp failure_state(state) when state in ["available", "scheduled"], do: "Waiting to retry"

  defp first_line(error), do: error |> String.split("\n", parts: 2) |> hd()

  defp held_back(:symbolic_link), do: "Symbolic link"
  defp held_back(:ignored), do: "Ignored"
  defp held_back(:not_a_regular_file), do: "Not a regular file"

  defp newest(nil), do: "None fetched"

  defp newest(snapshot) do
    date = Date.to_iso8601(snapshot.stated_on)

    case snapshot.state do
      :refused -> "#{date} · Refused · #{snapshot.refused_because}"
      :imported -> "#{date} · Imported"
      :verified -> "#{date} · Verified"
      :fetching -> "#{date} · Fetching"
    end
  end

  defp client_how(:given), do: "Configured"
  defp client_how(:registered), do: "Registered"

  defp hours_said(%{from: same, until: same}), do: "all day"

  defp hours_said(%{from: from, until: until, utc_offset_minutes: offset}) do
    clock = &Calendar.strftime(&1, "%H:%M")
    "#{clock.(from)}–#{clock.(until)} · #{utc_offset(offset)}"
  end

  defp utc_offset(0), do: "UTC"

  defp utc_offset(minutes) do
    sign = if minutes < 0, do: "−", else: "+"
    "UTC#{sign}" <> Calendar.strftime(Time.add(~T[00:00:00], abs(minutes), :minute), "%H:%M")
  end

  defp next(:unknown), do: "At start"
  defp next(moment), do: at(moment)

  defp finished(nil), do: "Never"
  defp finished(moment), do: at(moment)

  defp at(moment), do: Calendar.strftime(moment, "%-d %B %Y, %H:%M")
end
