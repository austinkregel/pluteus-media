defmodule Pluteus.Matching.PlaceKey do
  @moduledoc "The place res a gazetteer identifier names."

  use Ecto.Schema

  @primary_key {:geonameid, :integer, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "place_keys" do
    field :place_id, UUIDv7
  end

  @type t :: %__MODULE__{}
end
