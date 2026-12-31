defmodule PluteusWeb.ClockTest do
  @moduledoc "Moments and schedules as the settings pages say them."

  use ExUnit.Case, async: true

  alias Pluteus.LocalTime
  alias PluteusWeb.Clock

  @now ~U[2026-12-30 12:00:00.000000Z]

  test "a moment today is its time, and one on another day has its date" do
    [{_day, midnight}] = LocalTime.days(@now, 1)

    assert Clock.at(DateTime.add(midnight, 90, :minute), @now) == "01:30"
    assert Clock.at(DateTime.add(midnight, -30, :minute), @now) =~ ~r/\A\d+ Dec 23:30\z/
  end

  test "a date has its year where that is not this one" do
    assert Clock.day(~D[2026-11-30], ~D[2026-12-30]) == "30 Nov"
    assert Clock.day(~D[2025-11-30], ~D[2026-12-30]) == "30 Nov 2025"
  end

  test "a schedule is said in words" do
    assert Clock.every("* * * * *", 0) == "Every minute"
    assert Clock.every("*/10 * * * *", 0) == "Every 10 min"
    assert Clock.every("8-59/10 * * * *", 0) == "Every 10 min"
    assert Clock.every("10 * * * *", 0) == "Hourly at :10"
    assert Clock.every("30 4 * * *", 0) == "Daily at 04:30"
  end

  test "its hours are moved from UTC to the deployment's own" do
    assert Clock.every("0 2 * * *", -300) == "Daily at 21:00"
    assert Clock.every("30 23 * * *", 60) == "Daily at 00:30"
    assert Clock.every("40 * * * *", 330) == "Hourly at :10"
    assert Clock.every("*/5 * * * *", 330) == "Every 5 min"
  end

  test "every schedule the deployment runs can be said" do
    crontab =
      :pluteus
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:cron)
      |> Keyword.fetch!(:crontab)

    schedules = Enum.map(crontab, &elem(&1, 0))

    assert schedules != []
    for schedule <- schedules, do: assert(is_binary(Clock.every(schedule, -300)))
  end

  test "hours that begin when they end are the whole day" do
    assert Clock.hours(%{from: ~T[00:00:00], until: ~T[00:00:00]}) == "All day"
    assert Clock.hours(%{from: ~T[01:00:00], until: ~T[05:00:00]}) == "01:00–05:00"
  end
end
