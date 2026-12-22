defmodule Pluteus.Preferences.Preference do
  @moduledoc "One preference a principal holds."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Preferences.Registry
  alias Pluteus.Principals.Principal

  @primary_key false
  @foreign_key_type UUIDv7
  schema "principal_preferences" do
    belongs_to :principal, Principal, primary_key: true, type: UUIDv7

    field :key, :string, primary_key: true
    field :value, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "A preference a principal sets, with a key the registry names and a value inside its domain."
  def changeset(preference, attrs) do
    preference
    |> cast(attrs, [:principal_id, :key, :value])
    |> validate_required([:principal_id, :key, :value])
    |> validate_inclusion(:key, Registry.keys())
    |> validate_value()
    |> check_constraint(:key, name: :preference_key_is_known)
    |> unique_constraint([:principal_id, :key], name: :principal_preferences_pkey)
    |> foreign_key_constraint(:principal_id)
  end

  defp validate_value(changeset) do
    key = get_field(changeset, :key)
    value = get_field(changeset, :value)

    cond do
      changeset.errors != [] -> changeset
      is_nil(key) or is_nil(value) -> changeset
      Registry.admits?(key, value) -> changeset
      true -> add_error(changeset, :value, "is outside #{key}'s domain", domain: key)
    end
  end
end
