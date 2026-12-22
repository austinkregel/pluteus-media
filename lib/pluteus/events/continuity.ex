defmodule Pluteus.Events.Continuity do
  @moduledoc "Which of the positions a principal holds for one res a surface shows."

  alias Pluteus.Continuity.Registry
  alias Pluteus.Events.ResumePosition

  @typedoc "A position as the continuity rules weigh it."
  @type report :: %{
          required(:playing) => boolean(),
          required(:reported_at) => DateTime.t(),
          required(:sequence) => non_neg_integer(),
          optional(any()) => any()
        }

  @doc "The position a surface shows, or nil where there are none."
  @spec winner([report()], DateTime.t()) :: report() | nil
  def winner([], _now), do: nil
  def winner(positions, now), do: Enum.max_by(positions, &rank(&1, now))

  @doc "Whether a report has stopped speaking for the present."
  @spec idle?(report(), DateTime.t()) :: boolean()
  def idle?(%{playing: false}, _now), do: false

  def idle?(%{playing: true, reported_at: reported_at}, now) do
    DateTime.diff(now, reported_at, :millisecond) > Registry.reporting_interval_ms()
  end

  @doc "How far a resume would move a position backwards, and whether that is stated."
  @spec backwards(ResumePosition.t(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:stated, non_neg_integer()}
  def backwards(%ResumePosition{position: held, unit: unit}, resuming_at) do
    moved = max(held - resuming_at, 0)

    if moved > Registry.backwards_threshold(unit) do
      {:stated, moved}
    else
      {:ok, moved}
    end
  end

  defp rank(%{reported_at: reported_at, sequence: sequence} = report, now) do
    speaking_for_now = report.playing and not idle?(report, now)

    {
      if(speaking_for_now, do: 1, else: 0),
      DateTime.to_unix(reported_at, :microsecond),
      sequence,
      Map.get(report, :device_id)
    }
  end
end
