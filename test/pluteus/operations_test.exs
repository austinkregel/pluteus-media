defmodule Pluteus.OperationsTest do
  @moduledoc "What scheduled passes and the work they queue have done, and what failed."

  use Pluteus.DataCase, async: true

  import Pluteus.JobFixtures

  alias Pluteus.Operations
  alias Pluteus.Operations.Failures
  alias Pluteus.Workers.AcquireCorpus
  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.ResolveCredits
  alias Pluteus.Workers.VerifyAsset

  @now ~U[2026-12-30 12:00:00.000000Z]

  defp ago(minutes), do: DateTime.add(@now, -minutes, :minute)

  defp pass(worker), do: hd(Operations.passes(@now, fn named, _args -> named == worker end))

  describe "a pass" do
    test "gives its runs newest first, each with when it began, ended and how" do
      finished!(ResolveCredits, ago(20), took: 1_500)
      failed!(ResolveCredits, ago(10), "Interrupted", state: "retryable", attempt: 2)

      assert %{runs: [failed, finished]} = pass(ResolveCredits)

      assert %{outcome: :failed, state: "retryable", error: "Interrupted", attempts: 2} = failed
      assert failed.ended_at == ago(10)

      assert %{outcome: :finished, state: "completed", error: nil} = finished
      assert DateTime.diff(finished.ended_at, finished.began_at, :millisecond) == 1_500
    end

    test "is failing while its latest run failed, and not once one has finished since" do
      refute pass(ResolveCredits).failing?

      failed!(ResolveCredits, ago(20), "Interrupted", state: "cancelled")
      assert pass(ResolveCredits).failing?

      finished!(ResolveCredits, ago(10))
      refute pass(ResolveCredits).failing?
    end

    test "discarded with no error recorded is a run that failed, when it was discarded" do
      finished!(ResolveCredits, ago(20))
      failed_unsaid!(ResolveCredits, ago(10))

      assert %{failing?: true, runs: [failed, %{outcome: :finished}]} = pass(ResolveCredits)
      assert %{outcome: :failed, state: "discarded", error: nil} = failed
      assert failed.ended_at == ago(10)
    end

    test "counts what is running and waiting apart from its runs" do
      unfinished!(ResolveCredits, "executing")
      unfinished!(ResolveCredits, "available")

      assert %{running: 1, waiting: 1, runs: []} = pass(ResolveCredits)
    end

    test "of one corpus is apart from the same worker's pass over another" do
      finished!(AcquireCorpus, ago(5), args: %{"corpus" => "imdb"})

      runs =
        for pass <- Operations.passes(@now),
            pass.worker == AcquireCorpus,
            into: %{},
            do: {pass.args["corpus"], length(pass.runs)}

      assert runs == %{"imdb" => 1, "geonames" => 0, "musicbrainz" => 0, "open_library" => 0}
    end
  end

  describe "queued work" do
    test "says how much failed this week, and what failed latest" do
      failed!(AnalyseInput, ago(60), "earlier")
      failed!(AnalyseInput, ago(30), "latest")
      failed!(AnalyseInput, ago(8 * 24 * 60), "last week")
      failed!(VerifyAsset, ago(5), "another worker's")
      unfinished!(AnalyseInput, "executing")

      assert %{failed: 2, running: 1, waiting: 0, last_failure: last} =
               Enum.find(
                 Operations.queues(@now),
                 &(&1.worker == "Pluteus.Workers.AnalyseInput")
               )

      assert last == %{at: ago(30), error: "latest"}
    end
  end

  describe "failures" do
    @worker "Pluteus.Workers.AnalyseInput"

    test "are counted on the day each happened, beside what finished" do
      [{first, began} | _later] = week = Operations.week(@now)

      failed!(AnalyseInput, began, "Interrupted")
      failed!(AnalyseInput, DateTime.add(began, -1), "Interrupted")
      failed!(AnalyseInput, ago(1), "Interrupted")
      finished!(AnalyseInput, ago(1))
      finished!(AnalyseInput, ago(2))

      days = Failures.each_day(@worker, week)

      assert Enum.map(days, & &1.date) == Enum.map(week, &elem(&1, 0))
      assert hd(days) == %{date: first, failed: 1, finished: 0}
      assert %{failed: 1, finished: 2} = List.last(days)
      assert Enum.sum_by(days, & &1.failed) == 2
    end

    test "are grouped by the first line of the last error, most often first" do
      for minutes <- [50, 40],
          do:
            failed!(
              AnalyseInput,
              ago(minutes),
              "** (RuntimeError) fell over\n    a.ex:#{minutes}"
            )

      failed!(AnalyseInput, ago(5), "Interrupted")

      assert [
               %{error: "** (RuntimeError) fell over", count: 2, first: first, latest: latest},
               %{error: "Interrupted", count: 1}
             ] = Failures.errors(@worker, ago(24 * 60))

      assert {first, latest} == {ago(50), ago(40)}
    end

    test "with no error recorded are counted together, and apart from those with one" do
      for minutes <- [30, 20], do: failed_unsaid!(AnalyseInput, ago(minutes))
      failed!(AnalyseInput, ago(5), "Interrupted")

      assert [%{error: nil, count: 2}, %{error: "Interrupted", count: 1}] =
               Failures.errors(@worker, ago(24 * 60))

      assert [%{error: "Interrupted"}, %{error: nil}, %{error: nil}] =
               Failures.latest(@worker, ago(24 * 60), 3)
    end

    test "are listed latest first, with the whole error and the attempt" do
      failed!(AnalyseInput, ago(20), "earlier")
      failed!(AnalyseInput, ago(10), "one\ntwo", attempt: 4, args: %{"input_id" => "a"})

      assert [%{error: "one\ntwo", attempt: 4, max_attempts: 4, args: %{"input_id" => "a"}}] =
               Failures.latest(@worker, ago(24 * 60), 1)
    end
  end
end
