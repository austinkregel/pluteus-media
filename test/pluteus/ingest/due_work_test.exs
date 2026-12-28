defmodule Pluteus.Ingest.DueWorkTest do
  @moduledoc "What a pass over due work loads, and what one failing file does to the others."

  use Pluteus.DataCase, async: false

  import ExUnit.CaptureLog
  import Pluteus.IngestFixtures

  alias Pluteus.Analysis
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Storage

  @t0 ~U[2026-12-28 12:00:00.000000Z]

  setup do
    %{inbox: inbox!()}
  end

  describe "spec-04 §9 one file does not hold up the rest" do
    test "the others are placed and the pass fails with the error", %{inbox: inbox} do
      drop!(inbox, "A/01.flac", media!(:flac))
      drop!(inbox, "B/01.flac", media!(:flac, frequency: 500))
      drop!(inbox, "C/01.flac", media!(:flac, frequency: 600))
      acquire_settled!(inbox, @t0)

      [changed] = Ingest.acquisitions_from("A/01.flac")
      File.write!(Storage.path(changed.location), "other bytes")

      log =
        capture_log(fn ->
          assert_raise RuntimeError, ~r/#{changed.id} changed after/, fn ->
            Place.place_due(inbox)
          end
        end)

      assert log =~ changed.id
      assert Repo.get!(Acquisition, changed.id).state == :identified

      for path <- ["B/01.flac", "C/01.flac"] do
        assert [%Acquisition{state: :placed}] = Ingest.acquisitions_from(path)
      end
    end
  end

  describe "what was probed of a file is not loaded to find what is due" do
    setup %{inbox: inbox} do
      drop!(inbox, "A/01.flac", media!(:flac))
      acquire_settled!(inbox, @t0)
      :ok
    end

    test "to be placed", %{inbox: inbox} do
      [listing | _rest] =
        for query <- queries_during(fn -> Place.place_due(inbox) end),
            query =~ ~s(FROM "acquisitions"),
            do: query

      refute listing =~ "probe"
    end

    test "to be normalized or analysed", %{inbox: inbox} do
      Place.place_due(inbox)

      for work <- [&Normalize.normalize_due/0, &Analysis.inputs/0] do
        listing = Enum.find(queries_during(work), &(&1 =~ ~s(FROM "acquisitions")))

        assert listing
        refute listing =~ "probe"
      end
    end
  end

  test "a directory is looked at once however many of its files are due", %{inbox: inbox} do
    for number <- 1..3 do
      drop!(inbox, "A/0#{number}.flac", media!(:flac, frequency: 400 + number * 50))
    end

    acquire_settled!(inbox, @t0)

    settling =
      for query <-
            queries_during(fn ->
              assert [{_, :placed}, {_, :placed}, {_, :placed}] = Place.place_due(inbox)
            end),
          query =~ "inbox_directory" and query =~ "'recorded'" and query =~ "examine",
          do: query

    assert [_once] = settling
  end
end
