defmodule Pluteus.Workers.VerifyAsset do
  @moduledoc """
  Checks one asset's bytes against its recorded digest.

  One job per asset, and at most one waiting or running per asset at a time, so
  an hourly scheduling pass that finds a large library still due does not queue
  it twice. A single attempt: the outcome of a check is recorded whatever it is,
  and a check that could not run is itself surfaced rather than retried until it
  happens to succeed.

  The check is the deployment's own work, and what it records against the asset
  is attributed to the System principal (spec-06 §6.2). Nothing sets an actor
  for a job the queue runs, so this sets its own.

  Once the outcome is recorded the check is said to have finished, so a surface showing
  the asset as being checked can show what was found.

  A file in a library root that another tool replaced or took away since it was recorded
  is not checked, and the job is cancelled saying which: the root's next adoption pass
  records what happened to it ([spec-04] §4.9), and a check would have reported a
  removal or a replacement as damage. A root that is not mounted fails the job, naming
  the root, with nothing recorded.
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
