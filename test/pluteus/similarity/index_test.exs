defmodule Pluteus.Similarity.IndexTest do
  @moduledoc """
  The index of how songs sound: spec-09 §10.2, §11.1 and criteria 35, 37 and 40.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.SimilarityFixtures

  alias Pluteus.Similarity.Index
  alias Pluteus.Similarity.Registry
  alias Pluteus.Similarity.Vector
  alias Pluteus.Workers.IndexSound

  describe "the arithmetic" do
    @layout [
      %{weight: 1.0, scale: :linear, measures: ["a", "b"]},
      %{weight: 0.5, scale: :logarithmic, measures: ["c"]}
    ]

    test "each song is a direction of unit length from the library's middle" do
      bodies = [
        {"high", %{"a" => 3.0, "b" => 1.0, "c" => 1.0}},
        {"low", %{"a" => 1.0, "b" => 3.0, "c" => 100.0}}
      ]

      assert [{"high", high}, {"low", low}] = Index.vectors(bodies, @layout)
      assert_in_delta Enum.sum_by(high, &(&1 * &1)), 1.0, 1.0e-9
      assert high == Enum.map(low, &(-&1))

      # Two measures share a weight of 1 between them, and the third has half of it alone.
      [a, b, c] = Enum.map(high, &abs/1)
      assert_in_delta a, b, 1.0e-9
      assert_in_delta c / a, 0.5 * :math.sqrt(2), 1.0e-9
    end

    test "a song lacking a measure, or silent in one taken as a logarithm, is left out" do
      whole = [
        {"one", %{"a" => 1.0, "b" => 2.0, "c" => 3.0}},
        {"two", %{"a" => 2.0, "b" => 1.0, "c" => 4.0}}
      ]

      lacking = [
        {"short", %{"a" => 1.0, "c" => 3.0}},
        {"silent", %{"a" => 9.0, "b" => 2.0, "c" => 0.0}}
      ]

      assert Index.vectors(whole ++ lacking, @layout) == Index.vectors(whole, @layout)
    end

    test "a measure every song has alike, and a song at the middle of all, say nothing" do
      bodies = for n <- [1, 2, 3], do: {n, %{"a" => n / 1, "b" => 0.1, "c" => 7.3}}

      assert Index.vectors(bodies, @layout) == [{1, [-1.0, 0.0, 0.0]}, {3, [1.0, 0.0, 0.0]}]
    end
  end

  describe "building" do
    setup do
      songs = songs!(%{"One" => ["bright", "dark", "unheard"]})
      measured!(songs["bright"], %{"mfcc_02" => 5})
      measured!(songs["dark"], %{"mfcc_02" => -5})
      %{songs: songs}
    end

    test "the index holds the songs measured, and says which tool and version it is of",
         %{songs: songs} do
      assert Index.answering() == nil
      assert Index.refresh() == :built

      index = Index.answering()
      assert {index.tool_version.tool, index.tool_version.version} == {"pluteus-native", "1"}
      assert index.songs == 2
      assert index.layout == Registry.stored_layout("pluteus-native")
      assert held(index) == Enum.sort([songs["bright"], songs["dark"]])
    end

    test "it is built again when more has been measured, and only then", %{songs: songs} do
      assert Index.refresh() == :built
      assert Index.refresh() == :unchanged

      measured!(songs["unheard"], %{"mfcc_03" => 4})
      assert :ok = perform_job()
      assert Index.answering().songs == 3
      assert Index.refresh() == :unchanged

      # The same song measured again, as a holding whose file was replaced is.
      measured!(songs["unheard"], %{"mfcc_04" => 4})
      assert Index.refresh() == :built
      assert Index.answering().songs == 3
    end

    test "a new version of the tool has an index of its own, which answers once it holds as many",
         %{songs: songs} do
      assert Index.refresh() == :built
      first = Index.answering()

      measured!(songs["bright"], %{"mfcc_02" => 5}, "2")
      measured!(songs["unheard"], %{"mfcc_02" => 1}, "2")
      assert Index.refresh() == :built

      assert Index.answering().tool_version.version == "2"
      assert held(first) != []

      # The earlier one goes at the pass after it stops answering.
      assert Index.refresh() == :unchanged
      assert held(first) == []
    end

    test "while the new one holds fewer, the old one answers as it did", %{songs: songs} do
      assert Index.refresh() == :built
      before = held(Index.answering())

      # One song of two measured at the new version, and at the middle of a library of one.
      measured!(songs["bright"], %{"mfcc_02" => 5}, "2")
      assert Index.refresh() == :built
      assert Index.refresh() == :unchanged

      assert Index.answering().tool_version.version == "1"
      assert held(Index.answering()) == before
    end
  end

  test "with nothing measured there is nothing to build" do
    assert Index.refresh() == :unmeasured
    assert Index.answering() == nil
  end

  test "a tool whose measures the registry does not name has no layout" do
    assert_raise KeyError, fn -> Registry.layout("pluteus-sidecar") end
  end

  defp perform_job, do: IndexSound.perform(%Oban.Job{})

  defp held(index) do
    Repo.all(
      from v in Vector,
        where: v.tool_version_id == ^index.tool_version_id,
        order_by: v.track_id,
        select: v.track_id
    )
  end
end
