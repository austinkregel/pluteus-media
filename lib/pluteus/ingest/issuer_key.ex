defmodule Pluteus.Ingest.IssuerKey do
  @moduledoc "The name an issuer was grouped by, and the collective agent it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "issuer_keys" do
    field :issuer_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
