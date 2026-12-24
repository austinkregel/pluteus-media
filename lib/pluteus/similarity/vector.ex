defmodule Pluteus.Similarity.Vector do
  @moduledoc "How one song sounds, as a unit-length vector in its index's space."

  use Ecto.Schema

  @primary_key false
  @foreign_key_type UUIDv7
  schema "sound_vectors" do
    field :tool_version_id, UUIDv7, primary_key: true
    field :track_id, UUIDv7, primary_key: true
    field :vector, Pgvector.Ecto.Vector
  end

  @type t :: %__MODULE__{}
end
