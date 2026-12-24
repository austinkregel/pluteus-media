defmodule Pluteus.Surfaces.SamenessTest do
  @moduledoc "The words a pair of holdings is asked about in, for every category a holding is placed as."

  use ExUnit.Case, async: true

  alias Pluteus.Ingest.Registry, as: Ingest
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @levels ~w(same_work same_expression same_manifestation same_holding)a
  @placeholders ~w({kept} {other} {work} {expression} {expressions} {manifestation} {going} {credited})

  test "spec-03 §8.3 every category a holding is placed as says each level, and the nouns for the bin" do
    assert Surfaces.sameness_categories() ==
             Enum.sort(Surfaces.drawn_categories() ++ Ingest.companion_categories())

    for category <- [nil | Surfaces.sameness_categories()] do
      words = Surfaces.sameness(category)

      assert Map.keys(words.levels) |> Enum.sort() == Enum.sort(@levels)

      for {_key, word} <- Map.to_list(words.levels) ++ Map.to_list(words.nouns) do
        assert is_binary(word) and word != ""

        refute String.contains?(word, "_"),
               "#{inspect(category)} says #{word}, which is the model's spelling"
      end
    end
  end

  test "a song's pair is asked about as songs, recordings and tracks" do
    words = Surfaces.sameness("music_recording")

    assert words.levels.same_work == "The same song"
    assert words.levels.same_expression == "The same recording"
    assert words.nouns.manifestation == "track"
    assert words.nouns.digital_item == "file"
  end

  test "spec-10 §8.5 halves of no one category are said in words that claim none" do
    words = Surfaces.sameness(nil)

    assert words.levels.same_work == "The same thing"
    assert words.nouns.expression == "version"
  end

  test "every sentence names only what a card fills in" do
    for {name, sentence} <- Surfaces.sameness_said() do
      for placeholder <- Regex.scan(~r/\{[a-z]+\}/, sentence) |> List.flatten() do
        assert placeholder in @placeholders, "#{name} names #{placeholder}, which nothing fills"
      end
    end
  end

  test "a category nothing draws raises" do
    assert_raise KeyError, fn -> Surfaces.sameness("companion") end
  end
end
