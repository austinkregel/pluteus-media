defmodule Pluteus.Catalog.Asset do
  @moduledoc "One stored byte sequence realizing a digital item at one location."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Storage

  @essences ~w(lossy lossless unknown not_applicable)a

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "assets" do
    belongs_to :digital_item, DigitalItem, define_field: false
    field :digital_item_id, UUIDv7

    has_many :roles, AssetRole, foreign_key: :asset_id

    field :location, :string
    field :part_sequence, :integer

    field :size, :integer
    field :digest, :string
    field :digest_algorithm, :string
    field :format, :string
    field :essence, Ecto.Enum, values: @essences

    field :verified_at, :utc_datetime_usec
    field :verification_interval_seconds, :integer

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @spec essences() :: [atom()]
  def essences, do: @essences

  @doc "Whether normalizing this asset may write a second one."
  @spec normalization_plan(t()) :: :adopt | :re_encode
  def normalization_plan(%__MODULE__{essence: :lossless}), do: :re_encode

  def normalization_plan(%__MODULE__{essence: essence})
      when essence in [:lossy, :unknown, :not_applicable],
      do: :adopt

  def changeset(asset, attrs) do
    asset
    |> cast(attrs, [
      :id,
      :digital_item_id,
      :location,
      :part_sequence,
      :size,
      :digest,
      :digest_algorithm,
      :format,
      :essence,
      :verified_at,
      :verification_interval_seconds
    ])
    |> validate_required([
      :id,
      :digital_item_id,
      :location,
      :size,
      :format,
      :essence,
      :verification_interval_seconds
    ])
    |> require_digest_of_stored_bytes()
    |> check_constraint(:digest, name: :digest_names_its_algorithm)
    |> check_constraint(:essence, name: :essence_must_be_known)
    |> check_constraint(:size, name: :size_is_not_negative)
    |> check_constraint(:verification_interval_seconds,
      name: :verification_interval_is_positive
    )
    |> foreign_key_constraint(:id)
    |> foreign_key_constraint(:digital_item_id)
  end

  defp require_digest_of_stored_bytes(changeset) do
    location = get_field(changeset, :location)

    if is_binary(location) and Storage.library?(location),
      do: changeset,
      else: validate_required(changeset, [:digest, :digest_algorithm])
  end
end
