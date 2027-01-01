defmodule Pluteus.Catalog.ManifestationPart do
  @moduledoc "One manifestation as a component of another, at a position in it."

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Manifestation
  alias Pluteus.Lifecycle.RecycledRes

  @primary_key false
  @foreign_key_type UUIDv7
  schema "manifestation_parts" do
    belongs_to :whole, Manifestation, define_field: false
    belongs_to :part, Manifestation, define_field: false

    field :whole_id, UUIDv7
    field :part_id, UUIDv7
    field :position, :integer

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(manifestation_part, attrs) do
    manifestation_part
    |> cast(attrs, [:whole_id, :part_id, :position])
    |> validate_required([:whole_id, :part_id])
    |> check_constraint(:part_id, name: :manifestation_is_not_its_own_part)
    |> check_constraint(:position, name: :position_is_positive)
    |> unique_constraint([:whole_id, :part_id],
      name: :manifestation_parts_whole_id_part_id_index
    )
    |> unique_constraint([:whole_id, :position], name: :one_part_per_position)
    |> foreign_key_constraint(:whole_id)
    |> foreign_key_constraint(:part_id)
  end

  @doc "The parts not in the recycle bin, as a query bound as `:part`."
  @spec live() :: Ecto.Query.t()
  def live do
    from p in __MODULE__,
      as: :part,
      where:
        not exists(from r in RecycledRes, where: r.res_id == parent_as(:part).part_id, select: 1)
  end
end
