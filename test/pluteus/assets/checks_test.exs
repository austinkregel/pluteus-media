defmodule Pluteus.Assets.ChecksTest do
  @moduledoc "How many files have been checked, and what their latest checks found."

  use Pluteus.DataCase, async: true

  import Pluteus.HeldTwiceFixtures, only: [held!: 4]

  alias Pluteus.Assets

  test "with no file checked, every count is none" do
    held!("Tide", "film", "films/tide.mkv", bytes: "tide")
    assert Assets.checks() == %{checked: 0, changed: 0, unreadable: 0}
  end

  test "each file counts once, by its latest check" do
    [sound, changed, unreadable, mended] =
      for name <- ~w(sound changed unreadable mended),
          do: held!(name, "film", "films/#{name}.mkv", bytes: name).asset

    for {asset, outcomes} <- [
          {sound, [:verified, :verified]},
          {changed, [:verified, :mismatched]},
          {unreadable, [:verified, :unreadable]},
          {mended, [:mismatched, :verified]}
        ],
        {outcome, day} <- Enum.with_index(outcomes, 1) do
      at = DateTime.new!(Date.new!(2026, 12, day), ~T[04:00:00.000000])
      {:ok, _} = Assets.record_verification(asset, outcome, at)
    end

    assert Assets.checks() == %{checked: 4, changed: 1, unreadable: 1}

    assert Assets.findings() |> Enum.map(& &1.asset_id) |> Enum.sort() ==
             Enum.sort([changed, unreadable])
  end
end
