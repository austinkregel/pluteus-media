defmodule Pluteus.Ingest.NarrationKey do
  @moduledoc "The key a reading was grouped by, and the reading it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "narration_keys" do
    field :narration_manifestation_id, UUIDv7
    field :narration_digital_item_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
