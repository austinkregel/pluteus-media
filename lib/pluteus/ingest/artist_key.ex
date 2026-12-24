defmodule Pluteus.Ingest.ArtistKey do
  @moduledoc "The key an artist was created under, and the artist it names."

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "artist_keys" do
    field :artist_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
