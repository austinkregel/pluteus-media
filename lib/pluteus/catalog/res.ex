defmodule Pluteus.Catalog.Res do
  @moduledoc """
  The single identifier space every catalogued thing occupies.

  LRM places one top entity above all others, and this table holds it. Subtype
  tables key on a row here, so a relation whose range is "any res" is a plain
  foreign key.

  `kind` records which subtype a row belongs to. It is not a substitute for the
  subtype's own row.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @kinds ~w(
    res
    work
    expression
    manifestation
    item
    digital_item
    asset
    person
    collective_agent
    artist
    nomen
    place
    time_span
    address
    annotation
  )a

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "res" do
    field :kind, Ecto.Enum, values: @kinds

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Every kind a res row may take.

  `agent` is absent: LRM-E6 is the union of person and collective agent. An
  artist is an agent whose kind is undetermined (spec-01 §3.1); its row is
  narrowed to the kind it turns out to be.
  """
  @spec kinds() :: [atom()]
  def kinds, do: @kinds

  @doc """
  The kinds §6.1 exempts from LRM-R13's lower bound.

  A nomen is itself a res. A reified address is identified by the region it
  selects. An annotation is identified by its target, body and provenance.
  """
  @spec unnamed_kinds() :: [atom()]
  def unnamed_kinds, do: ~w(nomen address annotation)a

  @doc """
  Builds a changeset for a res.

  `id` is castable so seeded rows keep the identifier the release assigned
  (spec-01 §4.2). Left out, one is generated.
  """
  def changeset(res, attrs) do
    res
    |> cast(attrs, [:id, :kind])
    |> validate_required([:kind])
    |> check_constraint(:kind, name: :kind_must_be_known)
    |> unique_constraint(:id, name: :res_pkey)
  end
end
