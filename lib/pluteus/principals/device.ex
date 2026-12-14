defmodule Pluteus.Principals.Device do
  @moduledoc """
  The thing that plays: a client a principal has enrolled on (spec-06 §4).

  A device holds no principal. Each `Pluteus.Principals.DeviceCredential` names one
  principal, and a device may have several (§4.1).

  What lives here is what belongs to the device rather than to any credential on it.
  `label` is display text and not an identifier: identity is the device's `id`, which a
  resume position, an event and a play queue are keyed by ([spec-01] §11.4). Two devices
  may share a label.

  `player_number` is the device's on the OpenSubsonic surface, which types a player id as
  an integer (spec-07 §3.3).
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Principals.DeviceCredential

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "devices" do
    field :label, :string
    field :player_number, :integer, read_after_writes: true

    has_many :credentials, DeviceCredential, foreign_key: :device_id

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(device, attrs) do
    device
    |> cast(attrs, [:label])
    |> validate_required([:label])
  end
end
