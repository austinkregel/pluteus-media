defmodule Pluteus.Library.ReadingHoursTest do
  @moduledoc "When whole library files are read, and how much is queued at a time."

  use ExUnit.Case, async: false

  alias Pluteus.Library.ReadingHours

  setup do
    configured = Application.fetch_env!(:pluteus, ReadingHours)
    on_exit(fn -> Application.put_env(:pluteus, ReadingHours, configured) end)
    %{configured: configured}
  end

  defp hours(configured, from, until),
    do:
      Application.put_env(
        :pluteus,
        ReadingHours,
        Keyword.merge(configured, from: from, until: until)
      )

  test "the hours open at their start and close at their end", %{configured: configured} do
    hours(configured, ~T[01:00:00], ~T[05:00:00])

    refute ReadingHours.open?(~T[00:59:59])
    assert ReadingHours.open?(~T[01:00:00])
    assert ReadingHours.open?(~T[04:59:59])
    refute ReadingHours.open?(~T[05:00:00])
  end

  test "hours may cross midnight", %{configured: configured} do
    hours(configured, ~T[22:00:00], ~T[04:00:00])

    assert ReadingHours.open?(~T[23:30:00])
    assert ReadingHours.open?(~T[03:59:00])
    refute ReadingHours.open?(~T[04:00:00])
    refute ReadingHours.open?(~T[21:59:00])
  end

  test "equal hours never close", %{configured: configured} do
    hours(configured, ~T[00:00:00], ~T[00:00:00])

    assert ReadingHours.open?(~T[00:00:00])
    assert ReadingHours.open?(~T[13:00:00])
  end

  test "files are queued in order until the bytes allowed are reached", %{configured: configured} do
    Application.put_env(:pluteus, ReadingHours, Keyword.put(configured, :verification_bytes, 100))

    assert ReadingHours.next([60, 60, 60], :verification_bytes, 0, & &1) == [60, 60]
    assert ReadingHours.next([500, 1], :verification_bytes, 0, & &1) == [500]
    assert ReadingHours.next([60, 60], :verification_bytes, 90, & &1) == [60]
    assert ReadingHours.next([60], :verification_bytes, 100, & &1) == []
  end
end
