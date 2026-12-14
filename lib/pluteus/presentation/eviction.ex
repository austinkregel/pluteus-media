defmodule Pluteus.Presentation.Eviction do
  @moduledoc """
  Keeping the derivative cache within a bound ([spec-10] §11.6).

  Keeps the derivative cache within a bound (§11.6). An artefact not served within the
  idle period is evicted. Then, while the rest exceed the byte ceiling, the least
  recently served are evicted.

  **Nothing is exempt, including the profiles §20 generates at ingest.** The at-ingest
  profiles are generated again on the next pass over the holdings that need them.

  Eviction never touches a holding. Derivatives are regenerable from the master they
  name (spec-01 §13.7).
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Ingest.Finding
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Asset
  alias Pluteus.Presentation.EvictionRun
  alias Pluteus.Repo

  @doc """
  Runs one pass, and records that it ran.

  Returns the counts that the run row also records.
  """
  @spec run(DateTime.t()) :: %{
          considered: non_neg_integer(),
          evicted: non_neg_integer(),
          bytes_reclaimed: non_neg_integer()
        }
  def run(now \\ DateTime.utc_now()) do
    {:ok, started} = Repo.insert(EvictionRun.started_changeset(%{started_at: now}))

    held = by_least_recently_served()
    going = choose(held, now)

    for asset <- going, do: Presentation.discard(asset)

    counted = %{
      considered: length(held),
      evicted: length(going),
      bytes_reclaimed: Enum.sum(Enum.map(going, & &1.size))
    }

    {:ok, _finished} =
      started
      |> EvictionRun.finished_changeset(Map.put(counted, :finished_at, DateTime.utc_now()))
      |> Repo.update()

    counted
  end

  @doc """
  Whether the latest pass is overdue: it finished more than twice the period ago, or it
  started that long ago and has not finished (§11.6).
  """
  @spec overdue?(DateTime.t()) :: boolean()
  def overdue?(now \\ DateTime.utc_now()) do
    window = 2 * period_seconds()

    case Repo.one(from r in EvictionRun, order_by: [desc: r.started_at], limit: 1) do
      nil -> false
      %EvictionRun{finished_at: nil} = run -> DateTime.diff(now, run.started_at) > window
      %EvictionRun{finished_at: finished_at} -> DateTime.diff(now, finished_at) > window
    end
  end

  @doc """
  Records a finding where a pass is overdue.

  The insert is skipped while an open finding for `presentation/` exists.
  """
  @spec report_if_overdue(DateTime.t()) :: :ok
  def report_if_overdue(now \\ DateTime.utc_now()) do
    if overdue?(now) do
      {_inserted, nil} =
        Repo.insert_all(
          Finding,
          [
            %{
              id: UUIDv7.generate(),
              stage: :normalize,
              kind: "presentation_eviction_overdue",
              permanent: false,
              detail: %{window_seconds: 2 * period_seconds()},
              location: "presentation/",
              recorded_at: now,
              inserted_at: now,
              updated_at: now
            }
          ],
          on_conflict: :nothing,
          conflict_target:
            {:unsafe_fragment, "(location) WHERE location IS NOT NULL AND cleared_at IS NULL"}
        )
    end

    :ok
  end

  # Every idle artefact is chosen. The bytes of the others are summed, and the least
  # recently served of them are chosen until the sum is at or under the ceiling.
  defp choose(held, now) do
    {idle, fresh} = Enum.split_with(held, &idle?(&1, now))

    remaining = Enum.sum(Enum.map(fresh, & &1.size))

    idle ++ over_ceiling(fresh, remaining)
  end

  # `held` arrives least recently served first, which is the order §11.6 evicts in.
  defp over_ceiling(_fresh, remaining) when remaining <= 0, do: []

  defp over_ceiling(fresh, remaining) do
    ceiling = byte_ceiling()

    {going, _left} =
      Enum.reduce(fresh, {[], remaining}, fn asset, {going, total} ->
        if total > ceiling, do: {[asset | going], total - asset.size}, else: {going, total}
      end)

    Enum.reverse(going)
  end

  defp idle?(%Asset{last_served_at: last_served_at}, now),
    do: DateTime.diff(now, last_served_at, :second) > idle_seconds()

  defp by_least_recently_served do
    Repo.all(from p in Asset, order_by: [asc: p.last_served_at, asc: p.subject_id])
  end

  defp byte_ceiling, do: config(:byte_ceiling)
  defp idle_seconds, do: config(:idle_seconds)
  defp period_seconds, do: config(:eviction_period_seconds)

  defp config(key), do: :pluteus |> Application.fetch_env!(Presentation) |> Keyword.fetch!(key)
end
