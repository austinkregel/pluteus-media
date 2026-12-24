defmodule Pluteus.Catalog.Embodiment do
  @moduledoc "The many-to-many between expressions and the manifestations carrying them."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Manifestation

  @primary_key false
  @foreign_key_type UUIDv7
  schema "embodiments" do
    belongs_to :expression, Expression, define_field: false
    belongs_to :manifestation, Manifestation, define_field: false

    field :expression_id, UUIDv7
    field :manifestation_id, UUIDv7
    field :augmentation, :boolean, default: false

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(embodiment, attrs) do
    embodiment
    |> cast(attrs, [:expression_id, :manifestation_id, :augmentation])
    |> validate_required([:expression_id, :manifestation_id, :augmentation])
    |> unique_constraint([:expression_id, :manifestation_id],
      name: :embodiments_expression_id_manifestation_id_index
    )
  end
end
