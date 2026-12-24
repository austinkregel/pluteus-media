defmodule Pluteus.Annotations.ToolVersion do
  @moduledoc "One build of one deriving tool, ordered by when this system first recorded it."

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "tool_versions" do
    field :tool, :string
    field :version, :string
    field :sequence, :integer, read_after_writes: true

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(tool_version, attrs) do
    tool_version
    |> cast(attrs, [:tool, :version])
    |> validate_required([:tool, :version])
    |> unique_constraint([:tool, :version])
  end
end
