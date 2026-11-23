defmodule Pluteus.Catalog.Association do
  @moduledoc """
  LRM-R1, the association between any two res, carrying the refinement that says
  which association it is.

  LRM declares R1 at res level and expects implementations to refine it. §6.3
  refines it for place and time-span, and §7.5 refines it for the case where a
  household has already created something a later release then ships as a seed.
  One table carries all of them because the relation is one relation.

  The refinement vocabulary is seed data (§17), so nothing here constrains its
  values. The one refinement this module names is the one §7.5 makes normative:
  its effect on resolution is specified, not configured.

  An association says which layer it belongs to, as a nomen does: seeded, automatic or
  local. spec-05 lets matching replace an association it wrote and forbids it touching
  one a member asserted, and the layer is how the two are told apart.
  """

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

  @doc """
  The refinement linking two res that are one thing (§7.5).

  A household row and a seed the release later ships for the same concept are
  linked rather than merged. Merging would require mutating the seeded row,
  which §7.5 forbids, or discarding the local one, which throws away the
  household's own provenance and assigner.

  Read from the registry rather than written here, because §17 makes the refinements
  seed data: a release renaming one changes the file and nothing else.
  """
  @spec same_thing() :: String.t()
  def same_thing, do: Refinements.name!("same-thing")

  @doc """
  The associations in force, as a query a reader of a member-correctable relation starts
  from, bound as `:association`.

  Where one res is associated under one refinement from several layers, only the most
  authoritative layer's associations are in force: a publisher or a date a member stated
  replaces what placement read, which stays recorded beside it. A relation every layer
  adds to rather than replaces — §7.5's `same-thing` among them — is read from the table
  itself.
  """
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
