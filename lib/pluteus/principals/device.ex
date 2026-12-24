defmodule Pluteus.Principals.Device do
  @moduledoc "The thing that plays: a client a principal has enrolled on."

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
