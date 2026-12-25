defmodule Pluteus.Changes.Release do
  @moduledoc "Decides how far the change feed may be read."

  use GenServer

  require Logger

  alias Pluteus.Changes
  alias Pluteus.Repo

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "The highest number the feed may be read through."
  @spec released(GenServer.server()) :: non_neg_integer()
  def released(server \\ __MODULE__), do: GenServer.call(server, :released)

  @impl GenServer
  def init(opts) do
    Process.flag(:trap_exit, true)

    interval =
      Keyword.get_lazy(opts, :interval, fn ->
        Keyword.fetch!(Application.fetch_env!(:pluteus, __MODULE__), :interval)
      end)

    send(self(), :advance)
    {:ok, %{released: 0, pending: nil, interval: interval}}
  end

  @impl GenServer
  def handle_call(:released, _from, state), do: {:reply, state.released, state}

  @impl GenServer
  def handle_info(:advance, state) do
    Process.send_after(self(), :advance, state.interval)
    {:noreply, advance(state)}
  end

  defp advance(state) do
    state |> release() |> sample()
  rescue
    error in DBConnection.ConnectionError ->
      stay(state, error)

    error in Postgrex.Error ->
      if server_stopping?(error), do: stay(state, error), else: reraise(error, __STACKTRACE__)
  end

  defp stay(state, error) do
    Logger.error("The change feed stays at #{state.released}: #{Exception.message(error)}")
    state
  end

  defp server_stopping?(%Postgrex.Error{postgres: %{code: code}}),
    do: code in [:admin_shutdown, :crash_shutdown, :cannot_connect_now]

  defp server_stopping?(%Postgrex.Error{postgres: nil}), do: false

  defp release(%{pending: {number, xid}} = state) do
    if finished_before?(xid) do
      Changes.broadcast_released(number)
      %{state | released: number, pending: nil}
    else
      state
    end
  end

  defp release(state), do: state

  defp sample(%{pending: nil, released: released} = state) do
    case allocated() do
      number when number > released -> %{state | pending: {number, assign_xid()}}
      _nothing_new -> state
    end
  end

  defp sample(state), do: state

  defp allocated do
    [[number]] =
      Repo.query!(
        "SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM catalog_writes_id_seq"
      ).rows

    number
  end

  defp assign_xid do
    [[xid]] = Repo.query!("SELECT pg_current_xact_id()::text").rows
    xid
  end

  defp finished_before?(xid) do
    [[finished]] =
      Repo.query!("SELECT pg_snapshot_xmin(pg_current_snapshot()) >= $1::text::xid8", [xid]).rows

    finished
  end
end
