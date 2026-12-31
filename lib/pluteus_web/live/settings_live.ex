defmodule PluteusWeb.SettingsLive do
  @moduledoc "What the deployment is configured with and doing, for an Administrator, with passes to run now."

  use PluteusWeb, :surface

  alias Pluteus.Administration
  alias Pluteus.Catalog.Profile
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias Pluteus.StorageServices
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.NotFoundError
  alias PluteusWeb.Operations.Job
  alias PluteusWeb.Operations.Overview
  alias PluteusWeb.Passes

  @reread_gap_ms Application.compile_env!(:pluteus, [__MODULE__, :reread_gap_ms])

  @shown 8
  @more 24
  @most_shown 5_000

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    %Principal{role: "administrator"} = Principals.get_principal(socket.assigns.principal_id)

    if connected?(socket), do: Operations.subscribe()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:reread, :idle)}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket),
    do: {:noreply, socket |> assign(:params, params) |> observed()}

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
    %{name: name} = Enum.find(socket.assigns.jobs, &(&1.pass && &1.pass.key == key))

    {:noreply, socket |> put_flash(:info, asked(outcome, name)) |> observed()}
  end

  def handle_event("approve-storage-service", %{"id" => id}, socket),
    do: {:noreply, decided(socket, &Administration.approve_storage_service(&1, id))}

  def handle_event("revoke-storage-service", %{"id" => id}, socket),
    do: {:noreply, decided(socket, &Administration.revoke_storage_service(&1, id))}

  defp asked(:queued, name), do: "#{name} queued"
  defp asked(:already_queued, name), do: "#{name} already queued"

  defp decided(socket, decide) do
    actor = Principals.get_principal(socket.assigns.principal_id)

    case decide.(actor) do
      {:ok, _service} -> socket
      {:error, reason} -> put_flash(socket, :error, not_decided(reason))
    end
    |> observed()
  end

  defp not_decided(:no_such_service), do: "Request expired"
  defp not_decided(:already_approved), do: "Already approved"
  defp not_decided(:revoked), do: "Already revoked"
  defp not_decided(:not_permitted), do: "Administrators only"

  defp observed(socket) do
    now = DateTime.utc_now()

    socket
    |> assign(
      read_at: System.monotonic_time(:millisecond),
      now: now,
      reading_hours: Operations.reading_hours()
    )
    |> observed(socket.assigns.live_action, socket.assigns.params, now)
  end

  defp observed(socket, :index, params, now) do
    unread = shown!(params, "unread")

    assign(socket,
      page_title: "Settings",
      jobs: Passes.jobs(Operations.passes(now), Operations.queues(now)),
      roots: Operations.roots(),
      storage_services: StorageServices.list(now),
      unread: StorageServices.unread(unread),
      more_unread: ~p"/settings?#{%{unread: more(unread)}}",
      places: Operations.places(),
      ingest: Operations.ingest(),
      corpora: Operations.corpora(),
      sign_in: Operations.sign_in()
    )
  end

  defp observed(socket, :job, %{"name" => slug} = params, now) do
    job =
      Job.at(slug, now) ||
        raise NotFoundError, message: "no pass or queued work is named #{inspect(slug)}"

    runs = shown!(params, "runs")
    files = shown!(params, "files")

    assign(socket,
      page_title: "#{job.name} · Settings",
      jobs: [job],
      job: job,
      failed: Job.failed(job, now, files, socket.assigns.profile),
      runs_shown: runs,
      more_runs: ~p"/settings/jobs/#{slug}?#{%{runs: more(runs), files: files}}",
      more_failed: ~p"/settings/jobs/#{slug}?#{%{runs: runs, files: more(files)}}"
    )
  end

  defp more(shown), do: min(shown + @more, @most_shown)

  defp shown!(params, name) do
    case params |> Map.get(name, "#{@shown}") |> Integer.parse() do
      {count, ""} when count in 1..@most_shown ->
        count

      _other ->
        raise Plug.BadRequestError,
          message: "#{name} must be a whole number from 1 to #{@most_shown}"
    end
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
      socket={@socket}
      transport={@transport}
      page="settings"
    >
      <Layouts.flash_group flash={@flash} />
      <div id="settings" class="mx-auto flex max-w-[70rem] flex-col gap-6 px-4 py-6 sm:px-6">
        <Overview.overview
          :if={@live_action == :index}
          now={@now}
          jobs={@jobs}
          roots={@roots}
          services={@storage_services}
          unread={@unread}
          more_unread={@more_unread}
          reading_hours={@reading_hours}
          places={@places}
          ingest={@ingest}
          corpora={@corpora}
          sign_in={@sign_in}
        />
        <Job.job
          :if={@live_action == :job}
          job={@job}
          failed={@failed}
          reading_hours={@reading_hours}
          runs_shown={@runs_shown}
          more_runs={@more_runs}
          more_failed={@more_failed}
          now={@now}
        />
      </div>
    </Chrome.shell>
    """
  end
end
