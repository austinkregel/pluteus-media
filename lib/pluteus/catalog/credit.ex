defmodule Pluteus.Catalog.Credit do
  @moduledoc """
  Who a work's release credits, as it says it: LRM's statement of
  responsibility (spec-04 §6.4).

  A credit is a name in a role — an artist of a track, an album artist of a
  release — and names an agent from the moment it is placed: the artist for its
  MusicBrainz identifier, or for its name where it carries none (spec-01 §3.1).
  Which of LRM's two kinds of agent that artist is may be settled later, and
  narrowing it leaves the credit naming the same agent.

  A credit names a work or an expression, and the level is the distinction rather than a
  detail of storage: the author of a text is credited on the work and the narrator of a
  reading of it on the expression (§6.9), because what the narrator made is that rendering
  and not the text.

  Credits carry provenance: placement's are automatic, and a member's
  correction is local and outranks them.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Nomen

  @roles ~w(artist album_artist author narrator)a
  @provenances ~w(seeded automatic local)a
  @agent_kinds ~w(person collective_agent artist)a

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "credits" do
    field :work_id, UUIDv7
    field :expression_id, UUIDv7
    field :role, Ecto.Enum, values: @roles
    field :position, :integer
    field :name, :string
    field :musicbrainz_id, Ecto.UUID
    field :agent_id, UUIDv7
    field :agent_kind, Ecto.Enum, values: @agent_kinds
    field :provenance, Ecto.Enum, values: @provenances

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(credit, attrs) do
    credit
    |> cast(attrs, [
      :work_id,
      :expression_id,
      :role,
      :position,
      :name,
      :musicbrainz_id,
      :agent_id,
      :agent_kind,
      :provenance
    ])
    |> validate_required([:role, :position, :name, :provenance])
    |> check_constraint(:role, name: :credit_role_must_be_known)
    |> check_constraint(:position, name: :credit_position_is_positive)
    |> check_constraint(:provenance, name: :credit_provenance_must_be_known)
    |> check_constraint(:agent_kind, name: :credited_agent_is_an_agent)
    |> check_constraint(:agent_id, name: :credited_agent_link_is_whole)
    |> check_constraint(:work_id, name: :a_credit_names_a_work_or_an_expression)
    |> foreign_key_constraint(:work_id)
    |> foreign_key_constraint(:expression_id)
    |> foreign_key_constraint(:agent_id)
  end

  @doc """
  The roles a credit may be in.
  """
  @spec roles() :: [atom()]
  def roles, do: @roles

  @doc """
  The credits in force, as a query every reader of credits starts from, bound as
  `:credit`.

  A member's correction outranks placement's credits of the same role: where one work or
  expression carries credits of several provenances in a role, only those of the most
  authoritative are in force, so a role a member corrected says what the member said and
  nothing the tags said beside it — on the holding's own page, in a list, on the page of
  the person taken off it, and in what a search for them finds.
  """
  @spec in_force() :: Ecto.Query.t()
  def in_force do
    ranks = Enum.map(Nomen.provenance_rank(), &Atom.to_string/1)

    from c in __MODULE__,
      as: :credit,
      where:
        not exists(
          from o in __MODULE__,
            where: o.role == parent_as(:credit).role,
            where:
              o.work_id == parent_as(:credit).work_id or
                o.expression_id == parent_as(:credit).expression_id,
            where:
              fragment(
                "array_position(?::text[], ?::text) < array_position(?::text[], ?::text)",
                ^ranks,
                o.provenance,
                ^ranks,
                parent_as(:credit).provenance
              )
        )
  end
end
