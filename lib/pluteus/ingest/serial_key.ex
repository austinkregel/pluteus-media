defmodule Pluteus.Ingest.SerialKey do
  @moduledoc "The key a serial was grouped by, and the serial it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "serial_keys" do
    field :serial_work_id, UUIDv7
    field :serial_manifestation_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
