defmodule Pluteus.Surfaces.RecordingKindsTest do
  @moduledoc """
  What each kind of recording is called where a person reads or chooses it ([spec-10]
  §8.5). Two registries have to agree: the one that closes the performance vocabulary and
  the one that words it, so a value that can be recorded is never drawn as its spelling.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Catalog.WorkTypes
  alias Pluteus.Surfaces.Registry, as: Surfaces

  test "every value the vocabulary admits is worded, and nothing else is" do
    assert Enum.sort(Surfaces.recording_kinds()) == Enum.sort(WorkTypes.vocabulary("performance"))
  end

  test "each is named, described and said as one, in a person's words" do
    for value <- Surfaces.recording_kinds() do
      %{name: name, described: described, one: one} = Surfaces.recording_kind(value)

      for word <- [name, described, one] do
        assert is_binary(word) and word != ""
        refute String.contains?(word, "_")
      end

      assert one == String.downcase(one), "#{value} is said as #{one} mid-sentence"
    end

    assert Surfaces.recording_kind("demo").one == "a demo"
    assert Surfaces.unsaid_kind() == "Not said"
  end

  test "a value nothing words raises" do
    assert_raise KeyError, fn -> Surfaces.recording_kind("bootleg") end
  end
end
