defmodule PluteusWeb.MembersTest do
  @moduledoc "How the members of a serial are placed, measured and summed."

  use ExUnit.Case, async: true

  alias PluteusWeb.Members
  alias PluteusWeb.Surfaces.Medium

  defp member(fields) do
    Map.merge(
      %{
        season: nil,
        number: nil,
        name: "Pilot",
        held?: true,
        extent_ms: nil,
        resumed_ms: nil,
        watched?: false
      },
      Map.new(fields)
    )
  end

  test "a long length reads in hours and minutes, rounded to the minute" do
    assert Medium.running(21 * 60_000 + 29_000) == "21 min"
    assert Medium.running(21 * 60_000 + 30_000) == "22 min"
    assert Medium.running(3 * 3_600_000) == "3 h"
    assert Medium.running(12 * 3_600_000 + 54 * 60_000) == "12 h 54 min"
  end

  test "a member is placed by its season and number, by its number alone, or by its name" do
    assert Members.placed(member(season: 1, number: 3), "episode") == "season 1, episode 3"
    assert Members.placed(member(number: 7), "track") == "track 7"
    assert Members.placed(member(name: "Pilot"), "episode") == "\u2068Pilot\u2069"
  end

  test "the held members' lengths are summed, saying how many it covers when some are not recorded" do
    measured = [member(extent_ms: 3_600_000), member(extent_ms: 1_800_000)]

    assert measured |> Members.lasting() |> Members.lasted() == "1 h 30 min"

    assert (measured ++ [member(extent_ms: nil)]) |> Members.lasting() |> Members.lasted() ==
             "1 h 30 min in 2 of 3"

    assert [member(extent_ms: nil)] |> Members.lasting() |> Members.lasted() == nil

    assert [member(extent_ms: 600_000, held?: false)] |> Members.lasting() |> Members.lasted() ==
             nil
  end

  test "how much of a member is reached comes from its position, or whole once watched" do
    assert Members.reached_fraction(member(resumed_ms: 300_000, extent_ms: 1_200_000)) == 0.25
    assert Members.reached_fraction(member(watched?: true)) == 1.0
    assert Members.reached_fraction(member(resumed_ms: 300_000)) == nil
    assert Members.reached_fraction(member([])) == nil
  end

  test "members are keyed by season, by none beside seasons, and by nothing where none is seasoned" do
    seasoned = [member(season: nil), member(season: 1), member(season: 1), member(season: 2)]

    assert seasoned |> Members.seasons() |> Enum.map(&elem(&1, 0)) == ["none", "1", "2"]
    assert [member([]), member([])] |> Members.seasons() |> Enum.map(&elem(&1, 0)) == [nil]
  end

  test "members with no season before and after the seasons are listed together under none" do
    early = member(season: nil, name: "Special")
    late = member(season: nil, name: "Unplaced")
    seasons = Members.seasons([early, member(season: 1), late])

    assert Enum.map(seasons, &elem(&1, 0)) == ["none", "1"]
    assert List.keyfind!(seasons, "none", 0) |> elem(1) == [early, late]
  end
end
