defmodule Pluteus.Design.Watcher do
  @moduledoc "Regenerates the stylesheet when the design language changes on disk."

  use GenServer

  require Logger

  alias Pluteus.Design.Build
  alias Pluteus.Design.Tokens

  @settle 100

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl GenServer
  def init(_opts) do
    {:ok, watcher} = FileSystem.start_link(dirs: [Tokens.root()])
    FileSystem.subscribe(watcher)

    {:ok, %{pending: nil}}
  end

  @impl GenServer
  def handle_info({:file_event, _watcher, {path, _events}}, state) do
    if String.ends_with?(path, ".json") do
      {:noreply, settle(state)}
    else
      {:noreply, state}
    end
  end

  @impl GenServer
  def handle_info({:file_event, _watcher, :stop}, state) do
    {:stop, :file_watcher_stopped, state}
  end

  @impl GenServer
  def handle_info(:rebuild, state) do
    Tokens.forget()
    written = Build.write!()

    Logger.info("The design language changed; wrote #{Path.relative_to_cwd(written)}")

    {:noreply, %{state | pending: nil}}
  end

  defp settle(%{pending: pending} = state) do
    if pending, do: Process.cancel_timer(pending)

    %{state | pending: Process.send_after(self(), :rebuild, @settle)}
  end
end
