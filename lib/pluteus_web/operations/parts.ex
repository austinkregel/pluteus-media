defmodule PluteusWeb.Operations.Parts do
  @moduledoc "The marks and controls the settings pages are built from."

  use PluteusWeb, :html

  alias PluteusWeb.Clock
  alias PluteusWeb.Performance.Figures

  @ticks 12

  attr :status, :atom, required: true, values: [:error, :warning]

  def status_dot(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "inline-block size-2 shrink-0 rounded-full",
        dot(@status)
      ]}
    >
    </span>
    """
  end

  defp dot(:error), do: "bg-status-error forced-color-adjust-none"
  defp dot(:warning), do: "bg-status-warning forced-color-adjust-none"

  attr :runs, :list, required: true, doc: "the latest runs, newest first"

  def ticks(assigns) do
    latest = Enum.take(assigns.runs, @ticks)
    assigns = assign(assigns, latest: Enum.reverse(latest), said: ticks_said(latest))

    ~H"""
    <span :if={@latest == []} class="text-on-surface-muted">–</span>
    <span
      :if={@latest != []}
      dir="ltr"
      role="img"
      aria-label={@said}
      title={@said}
      class="inline-flex h-4 items-center gap-0.5 align-middle"
    >
      <span
        :for={run <- @latest}
        class={["block w-[0.1875rem]", tick(run.outcome)]}
      >
      </span>
    </span>
    """
  end

  defp tick(:failed), do: "h-4 bg-status-error forced-color-adjust-none"
  defp tick(:finished), do: "h-2 bg-chart-other forced-color-adjust-none"
  defp tick(:cancelled), do: "h-0.5 bg-chart-other forced-color-adjust-none"

  defp ticks_said(latest) do
    case Enum.frequencies_by(latest, & &1.outcome) do
      %{finished: all} = counts when map_size(counts) == 1 ->
        "Latest #{all} finished"

      counts ->
        endings =
          for outcome <- [:failed, :cancelled, :finished],
              count = counts[outcome],
              do: "#{count} #{outcome}"

        Enum.join(["Latest #{length(latest)}" | endings], " · ")
    end
  end

  attr :id, :string, required: true
  attr :pass, :map, required: true
  attr :name, :string, required: true

  def run_mark(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      phx-click="run"
      phx-value-pass={@pass.key}
      aria-label={"Run #{@name} now"}
      title={"Run #{@name} now"}
      class={[
        "inline-flex min-h-control-height min-w-control-height shrink-0 items-center justify-center",
        "rounded-md text-on-surface-muted hover:bg-fill-subtle-strong hover:text-on-surface-strong"
      ]}
    >
      <.icon name="hero-play-micro" />
    </button>
    """
  end

  attr :id, :string, required: true
  attr :pass, :map, required: true
  attr :label, :string, default: nil, doc: "its accessible name, where its text is not one"
  slot :inner_block, required: true

  def run_button(assigns) do
    ~H"""
    <.button
      type="button"
      id={@id}
      phx-click="run"
      phx-value-pass={@pass.key}
      aria-label={@label}
    >
      <.icon name="hero-play-micro" />{render_slot(@inner_block)}
    </.button>
    """
  end

  attr :job, :map, required: true
  attr :now, DateTime, required: true

  def last(assigns) do
    assigns = assign(assigns, said: activity(assigns.job), run: latest_run(assigns.job))

    ~H"""
    <span :if={@said} class="whitespace-nowrap text-on-surface-strong">{@said}</span>
    <span :if={!@said and !@run} class="whitespace-nowrap text-on-surface-muted">
      None this week
    </span>
    <span
      :if={!@said and @run}
      class={[
        "inline-flex items-center gap-2 whitespace-nowrap",
        if(@run.outcome == :failed, do: "text-on-surface-strong", else: "text-on-surface-muted")
      ]}
    >
      <.status_dot :if={@run.outcome == :failed} status={:error} />
      <span :if={@run.outcome == :failed} class="sr-only">Failed</span>
      {Clock.at(@run.ended_at, @now)}
    </span>
    """
  end

  @doc "What of a job is running and waiting, or nil where nothing is."
  @spec activity(PluteusWeb.Passes.job()) :: String.t() | nil
  def activity(job) do
    case {total(job, :running), total(job, :waiting)} do
      {0, 0} ->
        nil

      {1, 0} ->
        "Running"

      {running, 0} ->
        "#{Figures.count(running)} running"

      {0, waiting} ->
        "#{Figures.count(waiting)} waiting"

      {running, waiting} ->
        "#{Figures.count(running)} running · #{Figures.count(waiting)} waiting"
    end
  end

  @doc "How many of a job's runs, scheduled and queued, are in a state."
  @spec total(PluteusWeb.Passes.job(), :running | :waiting) :: non_neg_integer()
  def total(%{pass: pass, work: work}, state),
    do: Enum.sum(for half <- [pass, work], half != nil, do: Map.fetch!(half, state))

  defp latest_run(%{pass: %{runs: [latest | _earlier]}}), do: latest
  defp latest_run(_job), do: nil
end
