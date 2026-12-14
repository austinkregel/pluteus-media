defmodule Pluteus.Design.Watcher do
  @moduledoc """
  Regenerates the stylesheet when the design language changes on disk.

  Saving a file under `priv/design` regenerates `assets/css/tokens.css`, and Tailwind's
  own watcher takes it from there (A.10.1).

  **The cache is cleared first.** `Pluteus.Design.Tokens` holds each document in
  `:persistent_term` for the life of the node, so a rebuild forgets it first.

  Development only, by configuration. A release replaces `priv`; there is no `assets/`
  directory to write to.

  A token file that does not parse takes this process down with the error, which is the
  report. Its supervisor restarts it, and the next save rebuilds.
  """

  use GenServer

  require Logger

  alias Pluteus.Design.Build
  alias Pluteus.Design.Tokens

  # Saves within this many milliseconds are coalesced into one rebuild.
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

  # Stops when the watcher backend stops.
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
