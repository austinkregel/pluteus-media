defmodule PluteusWeb.Findings.Runs do
  @moduledoc "How far each run adding files of a kind a person said has come, and what it refused."

  use PluteusWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]
  import PluteusWeb.Findings.Parts
  import PluteusWeb.Performance.Charts, only: [card: 1]

  alias Pluteus.Ingest.SayKind
  alias PluteusWeb.Clock
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Words

  @latest 5
  @listed 20
  @shown_for_hours 24

  @reasons %{
    "gone" => "File gone",
    "no_longer_open" => "Already decided",
    "unreadable_beside" => "Unreadable file in its folder",
    "several_holdings" => "Several items in its folder",
    "covered" => "Already has a cover",
    "holding_not_added" => "Item beside it not added",
    "no_holding" => "No item with its name"
  }

  @doc "Has a page hear of every run, stop one, and open what one refused."
  @spec followed(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def followed(socket) do
    if connected?(socket), do: :ok = SayKind.subscribe()

    socket
    |> assign(runs: [], refused: %{})
    |> attach_hook(:runs, :handle_event, &asked/3)
  end

  defp asked("stop-run", %{"id" => id}, socket) do
    :ok = SayKind.stop(id)
    {:halt, assign(socket, :announcement, "Stopping")}
  end

  defp asked("show-refused", %{"id" => id}, socket) do
    {:halt,
     update(socket, :refused, fn refused ->
       if is_map_key(refused, id),
         do: Map.delete(refused, id),
         else: Map.put(refused, id, further(id, []))
     end)}
  end

  defp asked("more-refused", %{"of" => id}, socket) do
    {:halt, update(socket, :refused, &Map.update!(&1, id, fn listed -> further(id, listed) end))}
  end

  defp asked(_event, _params, socket), do: {:cont, socket}

  defp further(run_id, listed),
    do: listed ++ SayKind.refused(run_id, limit: @listed, offset: length(listed))

  @doc "Reads the runs again, and says once which of them ended since."
  @spec read(Phoenix.LiveView.Socket.t(), DateTime.t()) :: Phoenix.LiveView.Socket.t()
  def read(socket, now) do
    runs = gathered(now)

    case ended(socket.assigns.runs, runs) do
      nil -> assign(socket, :runs, runs)
      said -> assign(socket, runs: runs, announcement: said)
    end
  end

  defp gathered(now) do
    for run <- SayKind.runs(@latest), shown?(run, now) do
      Map.put(run, :refusals, if(run.refused > 0, do: SayKind.refusals(run.id), else: %{}))
    end
  end

  defp shown?(%{finished_at: nil}, _now), do: true

  defp shown?(%{finished_at: finished_at}, now),
    do: DateTime.diff(now, finished_at, :hour) < @shown_for_hours

  defp ended(before, now) do
    running = for %{finished_at: nil, id: id} <- before, into: MapSet.new(), do: id

    case for(%{finished_at: %DateTime{}} = run <- now, run.id in running, do: outcome(run)) do
      [] -> nil
      said -> Enum.join(said, " · ")
    end
  end

  attr :runs, :list, required: true
  attr :refused, :map, required: true, doc: "the refused files listed of each run opened"
  attr :now, DateTime, required: true

  def runs(assigns) do
    ~H"""
    <.card
      :for={run <- @runs}
      id={"run-#{run.id}"}
      title={run.kind |> Groups.counted() |> Words.capitalized()}
      said={said(run, @now)}
    >
      <:actions>
        <.button
          :if={run.state == :running}
          type="button"
          id={"run-#{run.id}-stop"}
          phx-click="stop-run"
          phx-value-id={run.id}
        >
          Stop
        </.button>
      </:actions>
      <div :if={run.finished_at == nil} aria-hidden="true" class="px-4 pt-4 pb-3">
        <span class="block h-1 w-full overflow-hidden rounded-full bg-fill-subtle-strong">
          <span
            class="block h-full rounded-full bg-chart-other forced-color-adjust-none"
            style={Figures.width(reached(run), run.total)}
          >
          </span>
        </span>
      </div>
      <p
        :if={run.finished_at == nil or run.added > 0}
        id={"run-#{run.id}-added"}
        class="px-4 py-3 text-body-sm tabular-nums text-on-surface-strong"
      >
        {Groups.counted(run.kind, run.added)} added
      </p>
      <p
        :if={run.left > 0}
        id={"run-#{run.id}-left"}
        class={[ruled(), "px-4 py-3 text-body-sm tabular-nums text-on-surface-muted"]}
      >
        {Figures.counted(run.left, "file", "files")} left undecided
      </p>
      <div
        :if={run.refused > 0}
        class={[ruled(), "flex flex-wrap items-center justify-between gap-x-4 gap-y-2 px-4 py-2"]}
      >
        <p id={"run-#{run.id}-refused"} class="min-w-0 text-body-sm text-on-surface-muted">
          <span class="tabular-nums text-on-surface-strong">
            {Figures.count(run.refused)} refused
          </span>
          · {refusals_said(run.refusals)}
        </p>
        <.button
          type="button"
          id={"run-#{run.id}-show"}
          phx-click="show-refused"
          phx-value-id={run.id}
          aria-expanded={to_string(is_map_key(@refused, run.id))}
          aria-controls={"run-#{run.id}-files"}
        >
          {if is_map_key(@refused, run.id), do: "Close", else: "Show #{Figures.count(run.refused)}"}
        </.button>
      </div>
      <div id={"run-#{run.id}-files"} hidden={not is_map_key(@refused, run.id)}>
        <ul class={ruled()}>
          <li
            :for={file <- Map.get(@refused, run.id, [])}
            class={[
              if(file.finding_id, do: linked_row(), else: row()),
              "md:grid-cols-[minmax(0,1fr)_minmax(0,18rem)]"
            ]}
          >
            <span class="flex min-w-0 flex-col">
              <.link
                :if={file.finding_id}
                id={"run-#{run.id}-file-#{file.acquisition_id}"}
                navigate={~p"/findings/kinds/#{kind_of(file.reason)}?#{[finding: file.finding_id]}"}
                class="text-on-surface-strong after:absolute after:inset-0 hover:underline"
              >
                <bdi class="wrap-anywhere">{Path.basename(file.path)}</bdi>
              </.link>
              <bdi :if={!file.finding_id} class="wrap-anywhere text-on-surface-strong">
                {Path.basename(file.path)}
              </bdi>
              <bdi class="text-caption wrap-anywhere text-on-surface-muted">
                {folder(file)}
              </bdi>
            </span>
            <span class="text-on-surface-muted">{reason(file.reason)}</span>
          </li>
        </ul>
        <.more
          :if={is_map_key(@refused, run.id)}
          id={"run-#{run.id}-files"}
          shown={length(@refused[run.id])}
          of={run.refused}
          event="more-refused"
          value={run.id}
        />
      </div>
    </.card>
    """
  end

  defp reached(run), do: run.added + run.refused + run.left

  defp said(%{finished_at: nil} = run, _now),
    do: "#{Figures.count(reached(run))} of #{Figures.count(run.total)}#{stopping(run.state)}"

  defp said(%{state: :stopped} = run, now), do: "Stopped #{Clock.at(run.finished_at, now)}"
  defp said(%{state: :finished} = run, now), do: "Finished #{Clock.at(run.finished_at, now)}"

  defp stopping(:stopping), do: " · stopping"
  defp stopping(:running), do: nil

  defp outcome(run) do
    [
      "#{Groups.counted(run.kind, run.added)} added",
      if(run.refused > 0, do: "#{Figures.count(run.refused)} refused"),
      if(run.left > 0, do: "#{Figures.count(run.left)} left undecided")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp refusals_said(refusals) do
    case Enum.sort_by(refusals, fn {reason, count} -> {-count, reason} end) do
      [{reason, _count}] ->
        reason(reason)

      several ->
        Enum.map_join(several, " · ", fn {reason, count} ->
          "#{reason(reason)} #{Figures.count(count)}"
        end)
    end
  end

  defp reason(reason), do: Map.get_lazy(@reasons, reason, fn -> Groups.title(reason) end)

  defp kind_of(reason), do: if(is_map_key(@reasons, reason), do: Groups.undecided(), else: reason)

  defp folder(%{root: root, path: path}) do
    case Path.dirname(path) do
      "." -> root || "Inbox"
      folder -> "#{root || "Inbox"}/#{folder}"
    end
  end
end
