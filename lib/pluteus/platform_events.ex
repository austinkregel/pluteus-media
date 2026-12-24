defmodule Pluteus.PlatformEvents do
  @moduledoc "Records and reads what happened to the holdings, for the whole household."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Events.PlatformEvent
  alias Pluteus.Repo

  @doc "Records that something happened to the holdings, and which principal did it."
  @spec record(String.t(), subject(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, PlatformEvent.t()} | {:error, Ecto.Changeset.t()}
  def record(type, subject, recorded_by, occurred_at \\ DateTime.utc_now())

  def record(type, {:res, res_id}, recorded_by, occurred_at),
    do: insert(%{type: type, res_id: res_id, recorded_by: recorded_by, occurred_at: occurred_at})

  def record(type, {:acquisition, acquisition_id}, recorded_by, occurred_at),
    do:
      insert(%{
        type: type,
        acquisition_id: acquisition_id,
        recorded_by: recorded_by,
        occurred_at: occurred_at
      })

  @typedoc "What an event is about: a res, or an acquisition."
  @type subject :: {:res, Ecto.UUID.t()} | {:acquisition, Ecto.UUID.t()}

  defp insert(attrs) do
    %PlatformEvent{}
    |> PlatformEvent.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Every platform event, most recent first, at most `limit` of them."
  @spec all(pos_integer()) :: [PlatformEvent.t()]
  def all(limit \\ 100) do
    Repo.all(from e in PlatformEvent, order_by: [desc: e.occurred_at, desc: e.id], limit: ^limit)
  end

  @doc "Every platform event about one res, most recent first."
  @spec about(Ecto.UUID.t()) :: [PlatformEvent.t()]
  def about(res_id) do
    Repo.all(
      from e in PlatformEvent,
        where: e.res_id == ^res_id,
        order_by: [desc: e.occurred_at, desc: e.id]
    )
  end

  @doc "Every platform event about one acquisition, most recent first."
  @spec about_acquisition(Ecto.UUID.t()) :: [PlatformEvent.t()]
  def about_acquisition(acquisition_id) do
    Repo.all(
      from e in PlatformEvent,
        where: e.acquisition_id == ^acquisition_id,
        order_by: [desc: e.occurred_at, desc: e.id]
    )
  end
end
