defmodule Pluteus.Events.Stopped do
  @moduledoc "Where a principal stopped in a res, as a surface resuming it says it."

  alias Pluteus.Events
  alias Pluteus.Events.Continuity
  alias Pluteus.Principals.Device
  alias Pluteus.Repo

  @type t :: %{
          position: non_neg_integer(),
          unit: atom(),
          on: :this | String.t(),
          at: DateTime.t(),
          was_at: non_neg_integer() | nil
        }

  @doc "Where principal_id stopped in res_id, as said on device_id, or nil where none is held."
  @spec of(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t() | nil) :: t() | nil
  def of(principal_id, res_id, device_id) do
    case Events.resume_position(principal_id, res_id) do
      nil ->
        nil

      winning ->
        %{
          position: winning.position,
          unit: winning.unit,
          on: on(winning.device_id, device_id),
          at: winning.reported_at,
          was_at: was_at(principal_id, res_id, device_id, winning)
        }
    end
  end

  defp on(same, same), do: :this
  defp on(device_id, _another), do: Repo.get!(Device, device_id).label

  defp was_at(principal_id, res_id, device_id, winning) do
    principal_id
    |> Events.positions_for(res_id)
    |> Enum.find(&(&1.device_id == device_id))
    |> case do
      nil ->
        nil

      held ->
        case Continuity.backwards(held, winning.position) do
          {:stated, _moved} -> held.position
          {:ok, _moved} -> nil
        end
    end
  end
end
