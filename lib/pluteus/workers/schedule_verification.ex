defmodule Pluteus.Workers.ScheduleVerification do
  @moduledoc """
  Queues a verification for every asset not currently known to be intact.

  spec-03 §5.2 requires verification to be a scheduled operation rather than an
  operator convention or a side effect of playback. This is the schedule; the
  checks themselves run one asset per job, bounded by the integrity queue.

  An asset in a library root that is not mounted is not queued: every one of its checks
  would fail on the same absent share. The schedule queues the rest, then fails naming
  each such root, and the next run queues its assets once it is mounted.
  """

  use Oban.Worker, queue: :integrity, max_attempts: 1

  alias Pluteus.Assets
  alias Pluteus.Library
  alias Pluteus.Storage
  alias Pluteus.Workers.VerifyAsset

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    unmounted = Library.roots() |> Enum.reject(&Library.mounted?/1)
    unreachable = MapSet.new(unmounted, & &1.name)

    Assets.unverified()
    |> Enum.reject(&MapSet.member?(unreachable, root_name(&1.location)))
    |> Enum.each(fn asset ->
      {:ok, _job} = Oban.insert(VerifyAsset.new(%{asset_id: asset.id}))
    end)

    Enum.each(unmounted, &Library.ensure_mounted!/1)
  end

  defp root_name(location) do
    if Storage.library?(location) do
      {root, _relative} = Storage.library_parts!(location)
      root.name
    end
  end
end
