defmodule Pluteus.LocalTime do
  @moduledoc "Moments and days in the deployment's own time zone."

  @doc "A moment as the deployment's clock reads it."
  @spec of(DateTime.t()) :: NaiveDateTime.t()
  def of(moment) do
    moment
    |> DateTime.to_unix(:millisecond)
    |> :calendar.system_time_to_local_time(:millisecond)
    |> NaiveDateTime.from_erl!()
  end

  @doc "The last `count` local days up to `now`, each as its date and when it began."
  @spec days(DateTime.t(), pos_integer()) :: [{Date.t(), DateTime.t()}]
  def days(now, count) do
    today = now |> of() |> NaiveDateTime.to_date()
    for back <- (count - 1)..0//-1, day = Date.add(today, -back), do: {day, began(day)}
  end

  defp began(day) do
    [first | _again] = Enum.flat_map([{0, 0, 0}, {1, 0, 0}], &utc(Date.to_erl(day), &1))
    first |> NaiveDateTime.from_erl!({0, 6}) |> DateTime.from_naive!("Etc/UTC")
  end

  defp utc(day, time), do: :calendar.local_time_to_universal_time_dst({day, time})
end
