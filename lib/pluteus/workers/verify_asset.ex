defmodule Pluteus.Workers.VerifyAsset do
  @moduledoc "Checks one asset's bytes against its recorded digest."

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
