defmodule Pluteus.Events.Continuity do
  @moduledoc """
  Which of the positions a principal holds for one res a surface shows
  ([spec-10] §13.3).

  Two devices may report different positions for one principal and one res. Reports
  fall into two tiers:

  - A session that was playing and is still reporting speaks for the present.
  - A paused session, and a playing session gone quiet beyond the reporting
    interval, speak only for the past.

  Every report in the first tier outranks every report in the second. Within a
  tier the greatest `{reported_at, sequence}` wins; the sequence separates two
  reports of one session that share a reporting time.

  A report is ranked by the time it was made, not the time it arrived.

  Nothing here reads the database.
  """

  alias Pluteus.Continuity.Registry
  alias Pluteus.Events.ResumePosition

  @typedoc """
  A position as §13.3 weighs it.
  """
  @type report :: %{
          required(:playing) => boolean(),
          required(:reported_at) => DateTime.t(),
          required(:sequence) => non_neg_integer(),
          optional(any()) => any()
        }

  @doc """
  The position a surface shows, or nil where there are none.

  `now` is when the question is asked, which the idle rule is measured against.
  """
  @spec winner([report()], DateTime.t()) :: report() | nil
  def winner([], _now), do: nil
  def winner(positions, now), do: Enum.max_by(positions, &rank(&1, now))

  @doc """
  Whether a report has stopped speaking for the present.

  Only a playing session can go idle.
  """
  @spec idle?(report(), DateTime.t()) :: boolean()
  def idle?(%{playing: false}, _now), do: false

  def idle?(%{playing: true, reported_at: reported_at}, now) do
    DateTime.diff(now, reported_at, :millisecond) > Registry.reporting_interval_ms()
  end

  @doc """
  How far a resume would move a position backwards, in the position's own unit,
  and whether that exceeds what §13.3 lets a surface do silently.
  """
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

  # Greater sorts first: tier, then reporting time, then sequence, then device.
  #
  # The time is a plain integer: a `%DateTime{}` in a tuple compares by its struct keys,
  # not by time.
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
