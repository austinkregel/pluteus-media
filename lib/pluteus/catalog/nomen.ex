defmodule Pluteus.Catalog.Nomen do
  @moduledoc "A designation and the res it refers to, held as an entity in its own right."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Res

  @provenances ~w(seeded automatic local)a

  @castable ~w(
    id
    res_id
    assigner_id
    derived_from_id
    assigner_kind
    provenance
    nomen_string
    scheme
    language
    language_unknown
    script
    context_of_use
    reference_source
    intended_audience
    script_conversion
  )a

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "nomens" do
    field :provenance, Ecto.Enum, values: @provenances, default: :local
    field :nomen_string, :string
    field :scheme, :string
    field :language, :string
    field :language_unknown, :boolean, default: false
    field :script, :string
    field :context_of_use, :string
    field :reference_source, :string
    field :intended_audience, :string
    field :script_conversion, :string

    belongs_to :res, Res, define_field: false
    belongs_to :assigner, Res, define_field: false
    belongs_to :derived_from, __MODULE__, define_field: false

    field :res_id, UUIDv7
    field :assigner_id, UUIDv7
    field :assigner_kind, Ecto.Enum, values: Res.kinds()
    field :derived_from_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Every provenance layer, ranked with the most authoritative first."
  @spec provenance_rank() :: [atom()]
  def provenance_rank, do: [:local, :automatic, :seeded]

  @doc "Builds a changeset for a nomen."
  def changeset(nomen, attrs) do
    nomen
    |> cast(attrs, @castable)
    |> validate_required([:id, :res_id, :nomen_string, :provenance])
    |> check_constraint(:provenance, name: :provenance_must_be_known)
    |> check_constraint(:language_unknown, name: :an_unknown_language_is_not_also_stated)
    |> foreign_key_constraint(:id)
    |> foreign_key_constraint(:res_id)
    |> check_constraint(:assigner_id, name: :assigner_link_is_whole)
    |> check_constraint(:assigner_kind, name: :assigner_is_an_agent)
    |> foreign_key_constraint(:assigner_id)
    |> foreign_key_constraint(:derived_from_id, name: :nomens_derived_from_id_fkey)
  end
end
