defmodule Pluteus.Catalog.Association do
  @moduledoc "The association between two res, carrying the refinement that names it."

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res

  @primary_key false
  @foreign_key_type UUIDv7
  schema "associations" do
    belongs_to :subject, Res, define_field: false
    belongs_to :object, Res, define_field: false

    field :subject_id, UUIDv7
    field :object_id, UUIDv7
    field :refinement, :string
    field :provenance, Ecto.Enum, values: [:seeded, :automatic, :local]

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "The refinement linking two res that are one thing."
  @spec same_thing() :: String.t()
  def same_thing, do: Refinements.name!("same-thing")

  @doc "The associations in force, as a query bound as `:association`."
  @spec in_force() :: Ecto.Query.t()
  def in_force do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    from a in __MODULE__,
      as: :association,
      where:
        not exists(
          from o in __MODULE__,
            where: o.subject_id == parent_as(:association).subject_id,
            where: o.refinement == parent_as(:association).refinement,
            where:
              fragment(
                "array_position(?::text[], ?::text) < array_position(?::text[], ?::text)",
                ^ranks,
                o.provenance,
                ^ranks,
                parent_as(:association).provenance
              )
        )
  end

  def changeset(association, attrs) do
    association
    |> cast(attrs, [:subject_id, :object_id, :refinement, :provenance])
    |> validate_required([:subject_id, :object_id, :refinement, :provenance])
    |> check_constraint(:object_id, name: :res_is_not_associated_with_itself)
    |> check_constraint(:provenance, name: :association_provenance_is_known)
    |> unique_constraint([:subject_id, :object_id, :refinement],
      name: :associations_triple_index
    )
    |> foreign_key_constraint(:subject_id)
    |> foreign_key_constraint(:object_id)
  end
end
