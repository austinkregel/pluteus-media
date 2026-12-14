defmodule Pluteus.Principals.DeviceCredential do
  @moduledoc """
  What a principal holds on a device (spec-06 §4.1, §4.2).

  A device may hold a credential for more than one principal, each separately
  revocable. The key is the pair: one row per principal per device, which is the unit
  [spec-10] criterion 55 requires be revocable.

  A device holding several credentials is an ambient session for the people enrolled on
  it (§4.1). Whether a deployment holds one at a time is recorded in spec-10 §18.3.

  `password_digest` and `password_sealed` are the credential's app password, as a digest
  and encrypted (`Pluteus.Principals.AppPassword`, spec-07 §3.2). A credential holds both
  or neither: a browser's holds neither, and neither does a revoked one.

  `granted` is the grant recorded for this credential (§4.2) and is not widened when the
  principal's role changes. `revocation_changeset/2` does not cast it. The vocabulary
  (`@grants`) excludes administration and identity mapping.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Principals.Device
  alias Pluteus.Principals.Principal

  # spec-07 §3.4, spec-06 §4.2 and spec-10 §18.3 name the same grants. `own_consumption`
  # covers reading and writing the principal's own consumption (§6.1). The
  # `grant_is_grantable` check states this vocabulary in the database.
  @grants ~w(read_catalog stream own_consumption)a

  @primary_key false
  @foreign_key_type UUIDv7
  schema "device_credentials" do
    belongs_to :device, Device, primary_key: true, type: UUIDv7
    belongs_to :principal, Principal, primary_key: true, type: UUIDv7

    field :password_digest, :string
    field :password_sealed, :binary, redact: true
    field :granted, {:array, Ecto.Enum}, values: @grants
    field :bound_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    field :revoked_by, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  Every operation a recorded grant may name.
  """
  @spec grantable() :: [atom()]
  def grantable, do: @grants

  @doc """
  A credential a principal takes on a device.

  `granted` has no default. Use `Pluteus.Authorization.grantable_to/1` for everything the
  role permits.
  """
  def changeset(credential, attrs) do
    credential
    |> cast(attrs, [
      :device_id,
      :principal_id,
      :password_digest,
      :password_sealed,
      :granted,
      :bound_at
    ])
    |> validate_required([:device_id, :principal_id, :granted, :bound_at])
    |> check_constraint(:granted, name: :grant_is_grantable)
    |> check_constraint(:password_sealed, name: :app_password_is_whole)
    |> unique_constraint(:password_digest)
    |> unique_constraint([:device_id, :principal_id], name: :device_credentials_pkey)
    |> foreign_key_constraint(:device_id)
    |> foreign_key_constraint(:principal_id)
  end

  @doc """
  Revokes one credential and clears its app password. `granted` is not castable.
  """
  def revocation_changeset(credential, attrs) do
    credential
    |> cast(attrs, [:revoked_at, :revoked_by])
    |> validate_required([:revoked_at, :revoked_by])
    |> change(password_digest: nil, password_sealed: nil)
    |> check_constraint(:revoked_at, name: :revocation_is_attributed)
    |> foreign_key_constraint(:revoked_by)
  end
end
