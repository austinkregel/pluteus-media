defmodule Pluteus.Catalog.Res do
  @moduledoc "The single identifier space every catalogued thing occupies."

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

  @doc "Every kind a res row may take."
  @spec kinds() :: [atom()]
  def kinds, do: @kinds

  @doc "The kinds that need no nomen."
  @spec unnamed_kinds() :: [atom()]
  def unnamed_kinds, do: ~w(nomen address annotation)a

  @doc "Builds a changeset for a res."
  def changeset(res, attrs) do
    res
    |> cast(attrs, [:id, :kind])
    |> validate_required([:kind])
    |> check_constraint(:kind, name: :kind_must_be_known)
    |> unique_constraint(:id, name: :res_pkey)
  end
end
