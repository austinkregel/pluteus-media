defmodule Pluteus.Surfaces.MakersTest do
  @moduledoc """
  How a category's maker is named for several holdings at once ([spec-10] §15.2, §8.5):
  in a credit role the catalogue holds, and in the household's words, so a selection of
  letters is asked whose hand they are in and a selection of songs whose they are.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Catalog.Credit
  alias Pluteus.Surfaces.Registry, as: Surfaces

  test "every entry is a drawn category, credited in a role the catalogue holds" do
    for category <- Surfaces.maker_categories() do
      assert category in Surfaces.drawn_categories()
      assert Surfaces.maker(category).role in Credit.roles()
    end
  end

  test "every word is a person's, and names only the count it is filled with" do
    for category <- Surfaces.maker_categories(),
        {key, word} <- Map.delete(Surfaces.maker(category), :role) |> Map.to_list() do
      refute String.contains?(word, "_"), "#{category}'s #{key} says #{word}"

      for placeholder <- Regex.scan(~r/\{[a-z]+\}/, word) |> List.flatten() do
        assert placeholder == "{count}", "#{category}'s #{key} names #{placeholder}"
      end
    end
  end

  test "a letter is asked about its hand, and a film credits no maker named here" do
    assert %{
             role: :author,
             action: "Name the hand",
             asked_many: "Whose hand are these {count} in?"
           } =
             Surfaces.maker("scan")

    assert %{role: :album_artist} = Surfaces.maker("album")
    assert Surfaces.maker("film") == nil
  end
end
