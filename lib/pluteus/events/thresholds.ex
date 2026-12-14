defmodule Pluteus.Events.Thresholds do
  @moduledoc """
  Decides what happens to a reported position (spec-10 §13.2).

  The category's regime in the registry selects one of two rules:

    * `"proportional"`: floor and ceiling are fractions of the extent, and the
      minimum length is in pages or milliseconds.
    * `"absolute"`: the floor is `floor_ms`, and the ceiling is `ceiling_remaining_ms`
      measured from the end of the extent.
    * `"none"`: no position is kept.

  Both rules measure against the extent. A nil extent yields `:unmeasured`. A
  category the registry does not name raises (spec-10 §20).
  """

  alias Pluteus.Continuity.Registry

  @typedoc """
  The result of `weigh/3`:

    * `:keep`: store the position.
    * `:below_floor`: discard the position.
    * `:consumed`: discard the position and record the res as consumed.
    * `:too_short`: keep no position; the extent is below the minimum length.
    * `:keeps_none`: the category's regime is `"none"`.
    * `:unmeasured`: the extent is nil (spec-01 §8.4).
  """
  @type outcome ::
          :keep | :below_floor | :consumed | :too_short | :keeps_none | :unmeasured

  @doc """
  What to do with a position in a res of this category, whose whole extent is
  `extent` in the position's own unit.
  """
  @spec weigh(String.t(), non_neg_integer(), non_neg_integer() | nil) :: outcome()
  def weigh(category, position, extent) do
    threshold = Registry.resume_threshold(category)

    case {threshold["regime"], extent} do
      {"none", _unmeasured_or_not} -> :keeps_none
      {_regime, nil} -> :unmeasured
      {"proportional", extent} -> proportional(threshold, position, extent)
      {"absolute", extent} -> absolute(threshold, position, extent)
    end
  end

  defp proportional(threshold, position, extent) do
    cond do
      extent < minimum(threshold) -> :too_short
      position < threshold["floor"] * extent -> :below_floor
      position > threshold["ceiling"] * extent -> :consumed
      true -> :keep
    end
  end

  defp absolute(threshold, position, extent) do
    cond do
      extent < minimum(threshold) -> :too_short
      position < threshold["floor_ms"] -> :below_floor
      extent - position < threshold["ceiling_remaining_ms"] -> :consumed
      true -> :keep
    end
  end

  # The minimum length is keyed by the unit of the category's positions.
  defp minimum(threshold),
    do: Map.fetch!(threshold, minimum_key(threshold))

  defp minimum_key(%{"unit" => "page"}), do: "minimum_length_pages"
  defp minimum_key(%{"unit" => "millisecond"}), do: "minimum_length_ms"
end
