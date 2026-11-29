defmodule Pluteus.Ingest.FindingWordsTest do
  @moduledoc """
  Every kind of finding is said in words a person reads, and one nobody worded is refused.
  """

  use Pluteus.DataCase, async: true

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Registry

  @stages Ecto.Enum.values(Finding, :stage)

  test "every kind says what was attempted, what happened and what may be done, at every stage" do
    for kind <- FindingWords.kinds(),
        stage <- stages_of(kind) do
      words = FindingWords.of(%Finding{kind: kind, stage: stage})

      for {part, said} <- words do
        assert is_binary(said) and String.trim(said) != "", "#{kind} says no #{part}"
      end
    end
  end

  test "a kind said differently per stage names only stages a finding is recorded at" do
    for kind <- FindingWords.kinds(),
        {stage, _remedy} <- by_stage(kind) do
      assert String.to_existing_atom(stage) in @stages, "#{kind} names a stage #{stage}"
    end
  end

  test "a kind the registry does not say is refused where it is recorded" do
    assert_raise Ecto.InvalidChangesetError, ~r/findings registry does not say/, fn ->
      Ingest.record_finding(%{
        stage: :acquire,
        kind: "nobody_has_worded_this",
        permanent: true,
        location: "a6/89/#{Ecto.UUID.generate()}"
      })
    end
  end

  test "a finding of a kind nobody has worded is not said as its raw name" do
    assert_raise ArgumentError, ~r/does not say/, fn ->
      FindingWords.of(%Finding{kind: "nobody_has_worded_this", stage: :acquire})
    end
  end

  defp by_stage(kind) do
    case Registry.read("findings")["of_kind"][kind]["remedy"] do
      remedy when is_binary(remedy) -> []
      by_stage -> by_stage
    end
  end

  defp stages_of(kind) do
    case by_stage(kind) do
      [] -> [:acquire]
      by_stage -> Enum.map(by_stage, fn {stage, _} -> String.to_existing_atom(stage) end)
    end
  end
end
