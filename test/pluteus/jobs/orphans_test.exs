defmodule Pluteus.Jobs.OrphansTest do
  @moduledoc "Which executing jobs are taken for interrupted, and what becomes of them."

  use Pluteus.DataCase, async: false

  alias Pluteus.Jobs.Orphans
  alias Pluteus.Jobs.Presence
  alias Pluteus.Jobs.Repo, as: JobsRepo
  alias Pluteus.Workers.PurgeExpired

  @now ~U[2026-12-27 12:00:00.000000Z]
  @hours_ago ~U[2026-12-27 03:00:00.000000Z]

  defp executing!(run_name, queue_uuid, changes \\ []) do
    {:ok, job} = Oban.insert(PurgeExpired.new(%{}, unique: nil, max_attempts: 2))

    job
    |> Ecto.Changeset.change(
      [
        state: "executing",
        attempt: 1,
        attempted_at: @hours_ago,
        attempted_by: [run_name, queue_uuid]
      ] ++ changes
    )
    |> JobsRepo.update!()
  end

  defp release(run_name \\ "this-run", queue_uuids \\ []),
    do: Orphans.release(fn -> {run_name, queue_uuids} end, @now)

  test "spec-04 §9 a job is not interrupted however long it takes while its run goes on" do
    run_name = Presence.run_name()
    presence = start_supervised!({Presence, run_name})
    Postgrex.query!(presence, "SELECT 1", [])
    job = executing!(run_name, "a-queue")

    assert release() == []
    assert JobsRepo.reload!(job).state == "executing"
  end

  test "spec-04 §9 a job whose run has ended is available again, with the interruption recorded" do
    run_name = Presence.run_name()
    presence = start_supervised!({Presence, run_name})
    Postgrex.query!(presence, "SELECT 1", [])
    :ok = stop_supervised(Presence)
    job = executing!(run_name, "a-queue")

    assert released_once_the_server_notices(job.id)

    assert %{state: "available", errors: [%{"error" => "Interrupted", "attempt" => 1}]} =
             JobsRepo.reload!(job)
  end

  test "a job of this run is an orphan only where its queue has ended" do
    kept = executing!("this-run", "a-live-queue")
    orphan = executing!("this-run", "an-ended-queue")

    assert release("this-run", ["a-live-queue"]) == [orphan.id]
    assert JobsRepo.reload!(kept).state == "executing"
  end

  test "an orphan with no attempt left is discarded" do
    job = executing!("an-ended-run", "a-queue", max_attempts: 1)

    assert release() == [job.id]
    assert %{state: "discarded", discarded_at: @now} = JobsRepo.reload!(job)
  end

  test "a job only just started is left while its run is still connecting" do
    executing!("a-starting-run", "a-queue", attempted_at: DateTime.add(@now, -5, :second))
    assert release() == []
  end

  test "each run has a name of its own" do
    refute Presence.run_name() == Presence.run_name()
  end

  defp released_once_the_server_notices(id, tries \\ 50) do
    case release() do
      [^id] ->
        true

      [] when tries > 0 ->
        Process.sleep(20)
        released_once_the_server_notices(id, tries - 1)
    end
  end
end
