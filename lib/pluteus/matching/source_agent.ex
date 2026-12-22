defmodule Pluteus.Matching.SourceAgent do
  @moduledoc "The collective agent a source is, found by the source's registry name."

  use Ecto.Schema

  @primary_key {:source, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "source_agents" do
    field :agent_id, UUIDv7
  end

  @type t :: %__MODULE__{}
end
