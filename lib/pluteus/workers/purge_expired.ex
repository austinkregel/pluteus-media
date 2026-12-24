defmodule Pluteus.Workers.PurgeExpired do
  @moduledoc "Closes the recycle-bin window."

  use Oban.Worker, queue: :lifecycle, max_attempts: 1

  alias Pluteus.Actor
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    purged =
      if Lifecycle.expired?(),
        do: Actor.as(Principals.system!().id, fn -> Lifecycle.purge_expired() end),
        else: []

    case Enum.flat_map(purged, & &1.bytes_not_removed) do
      [] -> :ok
      left -> {:error, {:bytes_not_removed, left}}
    end
  end
end
