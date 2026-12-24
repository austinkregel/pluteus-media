defmodule Pluteus.Ingest.TimeSpanKey do
  @moduledoc "The date a time-span was grouped by, and the time-span it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "time_span_keys" do
    field :time_span_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
