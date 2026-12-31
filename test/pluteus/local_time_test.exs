defmodule Pluteus.LocalTimeTest do
  @moduledoc "Days begin at midnight on the deployment's own clock."

  use ExUnit.Case, async: true

  alias Pluteus.LocalTime

  @noon ~U[2026-12-30 12:00:00.000000Z]

  test "the last days end with today and follow one another" do
    today = @noon |> LocalTime.of() |> NaiveDateTime.to_date()

    assert for({date, _began} <- LocalTime.days(@noon, 7), do: date) ==
             for(back <- 6..0//-1, do: Date.add(today, -back))
  end

  test "each begins at its own midnight" do
    for {date, began} <- LocalTime.days(@noon, 7),
        do: assert(LocalTime.of(began) == NaiveDateTime.new!(date, ~T[00:00:00]))
  end
end
