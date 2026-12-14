defmodule Pluteus.Events.ResumePosition do
  @moduledoc """
  How far through something a principal is, on one of its devices.

  This is current state, not event history (§11.1). A newer report for a device
  replaces that device's row. The row belongs to the principal who authenticated
  (§11.2).

  **A position is kept per device and per res** (§11.4). The device is part of the
  key. [spec-10] §13.3 names the device of the position it shows.

  The unit is stored with the position: a time for a recording, a page for a scan,
  a position in the index for reflowable text. Proportions are not stored (§8.4).

  `sequence` and `playing` come from the reporting session. §13.3 orders reports
  by them.
  """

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

  @doc """
  The fields §11.4 requires of every position.
  """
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
