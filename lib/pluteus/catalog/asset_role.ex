defmodule Pluteus.Catalog.AssetRole do
  @moduledoc "One role an asset plays."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Asset

  @role_classes ~w(acquired normalized redundant derived)a

  @primary_key false
  @foreign_key_type UUIDv7
  schema "asset_roles" do
    belongs_to :asset, Asset, define_field: false

    field :asset_id, UUIDv7, primary_key: true
    field :role, :string, primary_key: true
    field :role_class, Ecto.Enum, values: @role_classes

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @spec role_classes() :: [atom()]
  def role_classes, do: @role_classes

  @doc "Whether an asset playing a role of this class is kept in backup."
  @spec backed_up?(atom()) :: boolean()
  def backed_up?(role_class) when role_class in [:acquired, :normalized], do: true
  def backed_up?(role_class) when role_class in [:redundant, :derived], do: false

  def changeset(asset_role, attrs) do
    asset_role
    |> cast(attrs, [:asset_id, :role, :role_class])
    |> validate_required([:asset_id, :role, :role_class])
    |> check_constraint(:role_class, name: :role_class_must_be_known)
    |> unique_constraint([:asset_id, :role], name: :asset_roles_pkey)
    |> foreign_key_constraint(:asset_id)
  end
end
