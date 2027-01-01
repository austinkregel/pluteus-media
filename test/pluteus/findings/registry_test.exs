defmodule Pluteus.Findings.RegistryTest do
  @moduledoc "Every kind of finding has one section and a grouping, and every equation's scheme a name."

  use ExUnit.Case, async: true

  alias Pluteus.Findings.Registry
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Matching.Registry, as: Matching

  test "every kind the registry says is in exactly one section" do
    placed = Enum.flat_map(Registry.sections(), &Map.keys(&1.kinds))

    assert Enum.sort(placed) == FindingWords.kinds()
  end

  test "every kind is grouped by a rule the registry holds" do
    grouped = FindingWords.kinds() |> Registry.groupings() |> Enum.flat_map(&elem(&1, 1))

    assert Enum.sort(grouped) == FindingWords.kinds()
  end

  test "every scheme an identifier can be in has a name" do
    for scheme <- Matching.schemes(), do: assert(Registry.scheme!(scheme) != "")
  end

  test "every scheme two things can be joined by says what was joined" do
    joining =
      for scheme <- Matching.schemes(),
          Matching.level(scheme) in ["work", "aggregating_work", "expression"],
          do: scheme

    named = Registry.joined_by_scheme()

    for scheme <- joining, do: assert(Registry.joined!(Map.fetch!(named, scheme)) != "")
    assert Enum.sort(Map.keys(named)) == joining
  end
end
