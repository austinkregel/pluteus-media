defmodule Pluteus.Annotations.Derivation do
  @moduledoc "The identity of the code that produced a derived annotation, and its input."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Catalog.Res

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "derivations" do
    belongs_to :tool_version, ToolVersion
    field :input_id, UUIDv7
    field :parameters, :map
    field :derived_at, :utc_datetime_usec
    field :agent_id, UUIDv7
    field :agent_kind, Ecto.Enum, values: Res.kinds()

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(derivation, attrs) do
    derivation
    |> cast(attrs, [:tool_version_id, :input_id, :parameters, :derived_at, :agent_id, :agent_kind])
    |> validate_required([:tool_version_id, :input_id, :parameters, :derived_at])
    |> check_constraint(:agent_id, name: :agent_link_is_whole)
    |> check_constraint(:agent_kind, name: :agent_is_an_agent)
    |> foreign_key_constraint(:tool_version_id)
    |> foreign_key_constraint(:input_id)
    |> foreign_key_constraint(:agent_id, name: :derivations_agent_id_fkey)
  end
end
