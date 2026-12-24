defmodule Pluteus.Ingest.ReleaseKey do
  @moduledoc "The key a release was grouped by, and the release it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "release_keys" do
    field :release_manifestation_id, UUIDv7
    field :release_expression_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
