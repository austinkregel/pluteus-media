defmodule Pluteus.Catalog.Verification do
  @moduledoc "One recorded attempt to check that an asset's bytes are still the bytes recorded."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Asset

  @outcomes ~w(verified mismatched unreadable)a

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "verifications" do
    belongs_to :asset, Asset, define_field: false
    field :asset_id, UUIDv7

    field :outcome, Ecto.Enum, values: @outcomes
    field :occurred_at, :utc_datetime_usec
    field :reason, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @spec outcomes() :: [atom()]
  def outcomes, do: @outcomes

  def changeset(verification, attrs) do
    verification
    |> cast(attrs, [:id, :asset_id, :outcome, :occurred_at, :reason])
    |> validate_required([:asset_id, :outcome, :occurred_at])
    |> check_constraint(:outcome, name: :outcome_must_be_known)
    |> check_constraint(:reason, name: :only_an_unreadable_check_has_a_reason)
    |> foreign_key_constraint(:asset_id)
  end
end
