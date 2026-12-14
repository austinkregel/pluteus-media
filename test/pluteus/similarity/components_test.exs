defmodule Pluteus.Similarity.ComponentsTest do
  @moduledoc """
  The component set of some songs: spec-09 §7.3 and criterion 19.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Similarity.Components

  @measures 12
  @spread List.duplicate(0.1, @measures)

  setup do
    :rand.seed(:exsss, {1, 2, 3})
    :ok
  end

  # Songs scattered about the direction of one measure.
  defp about(measure, count, scatter \\ 0.1) do
    middle = 0.0 |> List.duplicate(@measures) |> List.replace_at(measure - 1, 1.0)
    for _song <- 1..count, do: Enum.map(middle, &(&1 + scatter * :rand.normal()))
  end

  defp strongest(%Components{centre: centre}),
    do: Enum.find_index(centre, &(&1 == Enum.max(centre))) + 1

  test "one song is its own component, every measure counting alike" do
    assert Components.of_song([0.6, 0.8, 0.0]) ==
             %Components{centre: [0.6, 0.8, 0.0], lens: [1.0, 1.0, 1.0]}
  end

  test "songs that sound alike are one component" do
    assert [component] = Components.fit(about(1, 20), @spread)
    assert strongest(component) == 1
  end

  test "songs in two groups that stand apart are two" do
    assert [_, _] = components = Components.fit(about(1, 8) ++ about(2, 8), @spread)
    assert components |> Enum.map(&strongest/1) |> Enum.sort() == [1, 2]
  end

  test "there are no more than the registry allows, however many groups there are" do
    songs = Enum.flat_map(1..8, &about(&1, 4, 0.02))
    assert [_, _, _, _, _] = Components.fit(songs, @spread)
  end

  test "what the songs share counts for more than what they differ in" do
    songs = for song <- about(1, 20, 0.05), do: List.replace_at(song, 1, :rand.normal() / 2)

    assert [%Components{lens: [shared, differing | _]}] = Components.fit(songs, @spread)
    assert shared > 1 and differing < 1
  end

  test "the same songs are always fitted to the same components" do
    songs = about(1, 8) ++ about(2, 8)
    assert Components.fit(songs, @spread) == Components.fit(songs, @spread)
  end

  test "two opposite songs have nothing in common, and no songs have no component" do
    assert Components.fit([[1.0, 0.0], [-1.0, 0.0]], [0.5, 0.5]) == []
    assert Components.fit([], @spread) == []
  end
end
