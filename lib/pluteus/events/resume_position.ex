defmodule Pluteus.Events.ResumePosition do
  @moduledoc "How far through something a principal is, on one of its devices."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.Res
  alias Pluteus.Principals.Device
  alias Pluteus.Principals.Principal

  @primary_key false
  @foreign_key_type UUIDv7
  schema "resume_positions" do
    belongs_to :principal, Principal, define_field: false
    belongs_to :res, Res, define_field: false
    belongs_to :device, Device, define_field: false

    field :principal_id, UUIDv7, primary_key: true
    field :res_id, UUIDv7, primary_key: true
    field :device_id, UUIDv7, primary_key: true

    field :position, :integer
    field :unit, Ecto.Enum, values: Extent.units()
    field :reported_at, :utc_datetime_usec
    field :sequence, :integer
    field :playing, :boolean
    field :comment, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @required ~w(principal_id res_id device_id position unit reported_at sequence playing)a

  @doc "The fields every position requires."
  @spec required() :: [atom()]
  def required, do: @required

  def changeset(position, attrs) do
    position
    |> cast(attrs, @required ++ [:comment])
    |> validate_required(@required)
    |> check_constraint(:position, name: :position_is_not_negative)
    |> check_constraint(:sequence, name: :sequence_is_not_negative)
    |> check_constraint(:unit, name: :unit_must_be_known)
    |> foreign_key_constraint(:principal_id)
    |> foreign_key_constraint(:res_id)
    |> foreign_key_constraint(:device_id)
  end
end
