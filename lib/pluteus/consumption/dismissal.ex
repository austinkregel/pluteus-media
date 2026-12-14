defmodule Pluteus.Consumption.Dismissal do
  @moduledoc """
  That a principal dismissed a res from its Continue list, and when.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  schema "continue_dismissals" do
    field :principal_id, UUIDv7, primary_key: true
    field :res_id, UUIDv7, primary_key: true
    field :dismissed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(dismissal, attrs) do
    dismissal
    |> cast(attrs, [:principal_id, :res_id, :dismissed_at])
    |> validate_required([:principal_id, :res_id, :dismissed_at])
    |> foreign_key_constraint(:res_id)
  end
end
