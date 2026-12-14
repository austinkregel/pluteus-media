defmodule Pluteus.Workers.ScheduleVerification do
  @moduledoc """
  Queues a verification for every asset not currently known to be intact.

  Verification is a scheduled operation (spec-03 §5.2). The checks run one asset per
  job, in the integrity queue.

  An asset in a library root that is not mounted is not queued. The schedule queues the
  rest, then fails naming each such root. The next run queues their assets once the
  root is mounted.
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
