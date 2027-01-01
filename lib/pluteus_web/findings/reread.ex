defmodule PluteusWeb.Findings.Reread do
  @moduledoc "When a findings page reads again after files were checked or added, however many were at once."

  import Phoenix.Component, only: [assign: 3]

  @gap_ms Application.compile_env!(:pluteus, [__MODULE__, :gap_ms])

  @doc "A page that has just read, with nothing asked of it since."
  @spec done(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def done(socket),
    do: assign(socket, :reread, {:idle, System.monotonic_time(:millisecond)})

  @doc "Has the page sent `:reread` once, no sooner than the gap after it last read."
  @spec asked(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def asked(%{assigns: %{reread: :due}} = socket), do: socket

  def asked(%{assigns: %{reread: {:idle, read_at}}} = socket) do
    wait = max(read_at + @gap_ms - System.monotonic_time(:millisecond), 0)
    Process.send_after(self(), :reread, wait)
    assign(socket, :reread, :due)
  end
end
