defmodule Pluteus.Workers.ScheduleVerification do
  @moduledoc "Queues a verification for each asset not currently known to be intact, a library's only in the reading hours."

  use Oban.Worker, queue: :integrity, max_attempts: 1

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Verification
  alias Pluteus.Jobs
  alias Pluteus.Library
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Repo
  alias Pluteus.StorageServices
  alias Pluteus.Workers.VerifyAsset

  @unfinished ~w(available scheduled executing retryable)

  @recheck_seconds 3_600

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()

    stored = from a in Assets.unverified_query(now), where: not like(a.location, "library:%")
    stored |> least_recent_first(now) |> Repo.all() |> Enum.each(&queue/1)

    if ReadingHours.open?(), do: queue_library(now), else: :ok
  end

  defp queue_library(now) do
    unmounted = Library.roots() |> Enum.reject(&Library.mounted?/1)
    unreachable = Enum.map(unmounted, & &1.name)
    waiting = waiting() ++ StorageServices.asked()

    from(a in Assets.library_due_query(now),
      where: a.id not in ^waiting,
      where: fragment("split_part(?, ':', 2)", a.location) not in ^unreachable,
      where: not is_nil(a.digest)
    )
    |> least_recent_first(now)
    |> Repo.all()
    |> ReadingHours.next(:verification_bytes, bytes_of(waiting), & &1.size)
    |> Enum.each(&queue/1)

    Enum.each(unmounted, &Library.ensure_mounted!/1)
  end

  defp least_recent_first(assets, now) do
    recently = DateTime.add(now, -@recheck_seconds, :second)

    checks =
      from v in Verification,
        group_by: v.asset_id,
        select: %{
          asset_id: v.asset_id,
          last: max(v.occurred_at),
          last_failed: filter(max(v.occurred_at), v.outcome != :verified)
        }

    from a in assets,
      left_join: checked in subquery(checks),
      on: checked.asset_id == a.id,
      where: is_nil(checked.last_failed) or checked.last_failed < ^recently,
      order_by: [asc_nulls_first: checked.last, asc: a.id],
      select: %{id: a.id, size: a.size}
  end

  defp waiting do
    worker = inspect(VerifyAsset)

    Jobs.Repo.all(
      from j in Oban.Job,
        where: j.worker == ^worker and j.state in @unfinished,
        select: fragment("?->>'asset_id'", j.args)
    )
  end

  defp bytes_of(waiting) do
    Repo.one(
      from a in Asset,
        where: a.id in ^waiting,
        select: type(coalesce(sum(a.size), 0), :integer)
    )
  end

  defp queue(%{id: id}), do: {:ok, _job} = Oban.insert(VerifyAsset.new(%{asset_id: id}))
end
