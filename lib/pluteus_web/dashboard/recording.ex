defmodule PluteusWeb.Dashboard.Recording do
  @moduledoc "The line above each performance table: since when, whether it is still recording, and a reset."

  use Phoenix.Component

  alias PluteusWeb.Performance
  alias PluteusWeb.Words

  attr :about, :map, required: true, doc: "from `PluteusWeb.Performance.about/0`"
  attr :unrecorded?, :boolean, default: false, doc: "whether the link names nothing recorded"

  def recording(assigns) do
    ~H"""
    <div id="performance-recording" class="d-flex align-items-center mb-3">
      <span class="text-muted">Since {Calendar.strftime(@about.since, "%Y-%m-%d %H:%M:%S")} UTC</span>
      <span :if={@unrecorded?} id="performance-unrecorded" class="text-danger ml-3">
        Not recorded
      </span>
      <span :if={!@about.recording?} id="performance-stopped" class="text-danger ml-3">
        Stopped recording
      </span>
      <span :if={@about.turned_away > 0} id="performance-full" class="text-danger ml-3">
        Full · {Words.figures(@about.turned_away)} not kept
      </span>
      <button
        id="performance-reset"
        type="button"
        phx-click="reset"
        class="btn btn-primary btn-sm ml-3"
      >
        Reset
      </button>
    </div>
    """
  end

  @doc "Forgets everything recorded and reads the line again."
  @spec reset(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def reset(socket) do
    :ok = Performance.reset()
    read(socket)
  end

  @doc "Reads the line."
  @spec read(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def read(socket), do: assign(socket, :about, Performance.about())
end
