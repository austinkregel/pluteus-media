defmodule Pluteus.Workers.VerifyAsset do
  @moduledoc """
  Checks one asset's bytes against its recorded digest.

  One job per asset, with at most one waiting or running per asset at a time. A single
  attempt. The outcome of a check is recorded whatever it is. A check that could not run
  is surfaced; it is not retried.

  What the check records is attributed to the System principal (spec-06 §6.2). The
  queue sets no actor, so this job sets its own.

  Once the outcome is recorded the check is said to have finished.

  A file in a library root that was replaced or removed since it was recorded is not
  checked; the job is cancelled, naming the file. The root's next adoption pass records
  what happened ([spec-04] §4.9). A root that is not mounted fails the job, naming the
  root, with nothing recorded.
  """

  use Oban.Worker,
    queue: :integrity,
    max_attempts: 1,
    unique: [keys: [:asset_id], states: :incomplete, period: :infinity]

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"asset_id" => asset_id}}) do
    case Lifecycle.state(asset_id) do
      {:purged, _res, _tombstone} ->
        {:cancel, :purged_before_verification}

      _present ->
        checked = Actor.as(Principals.system!().id, fn -> Assets.verify(asset_id) end)
        :ok = Assets.broadcast_checked(asset_id)
        finished(checked)
    end
  end

  defp finished({:ok, _changes}), do: :ok
  defp finished({:not_checked, :replaced}), do: {:cancel, :replaced_in_its_library_root}
  defp finished({:not_checked, :gone}), do: {:cancel, :gone_from_its_library_root}
end
