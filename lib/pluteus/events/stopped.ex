defmodule Pluteus.Events.Stopped do
  @moduledoc """
  Where a principal stopped in a res, as a surface resuming it says it ([spec-10] §13.3).

  The position is the one `Pluteus.Events.resume_position/2` answers, of the several the
  principal's devices may hold. The device it came from is said as this one or by the label
  it was enrolled under, which is a display string and never an identifier.

  Where the device asking was further on than the position that wins, resuming moves it
  backwards, and past the threshold the registry names a surface has to say so. What it
  says is here: how far this device had reached, since the winning position is already
  given with where it came from.
  """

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

  @doc """
  Where `principal_id` stopped in `res_id`, as said on `device_id`, or nil where no
  position is held.
  """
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

  # One unit per res (§13.2), so the two are comparable whichever device each is from.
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
