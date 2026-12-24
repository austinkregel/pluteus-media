defmodule Pluteus.Catalog.Expression do
  @moduledoc "A distinct combination of signs realizing one work."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Attributes
  alias Pluteus.Catalog.Work

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "expressions" do
    belongs_to :work, Work, define_field: false
    field :work_id, UUIDv7
    field :significant_attributes, :map, default: %{}
    field :attributes_said, :map, default: %{}

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(expression, attrs) do
    expression
    |> cast(attrs, [:id, :work_id])
    |> validate_required([:id, :work_id])
    |> foreign_key_constraint(:id)
    |> foreign_key_constraint(:work_id)
  end

  @doc "The attributes this expression carries, refused where the work's type does not name them."
  @spec attributes_changeset(t(), map(), [String.t()]) :: Ecto.Changeset.t()
  def attributes_changeset(expression, attrs, permitted) do
    expression
    |> cast(attrs, [:significant_attributes, :attributes_said])
    |> Attributes.only(:significant_attributes, permitted)
  end
end
