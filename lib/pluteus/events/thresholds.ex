defmodule Pluteus.Events.Thresholds do
  @moduledoc "Decides what happens to a reported position."

  alias Pluteus.Continuity.Registry

  @typedoc "The result of weigh/3."
  @type outcome ::
          :keep | :below_floor | :consumed | :too_short | :keeps_none | :unmeasured

  @doc "What to do with a position in a res of this category, whose extent is extent."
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

  defp minimum(threshold),
    do: Map.fetch!(threshold, minimum_key(threshold))

  defp minimum_key(%{"unit" => "page"}), do: "minimum_length_pages"
  defp minimum_key(%{"unit" => "millisecond"}), do: "minimum_length_ms"
end
