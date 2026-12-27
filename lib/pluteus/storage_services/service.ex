defmodule Pluteus.StorageServices.Service do
  @moduledoc "A storage service that asked to join, and whether an Administrator approved it."

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "storage_services" do
    field :key_digest, :string, redact: true
    field :code, :string
    field :name, :string
    field :version, :string
    field :roots, {:array, :string}
    field :last_seen_at, :utc_datetime_usec
    field :approved_at, :utc_datetime_usec
    field :approved_by, UUIDv7
    field :revoked_at, :utc_datetime_usec
    field :revoked_by, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "What a service says of itself."
  def said_changeset(service, said, now) do
    service
    |> cast(said, [:name, :version, :roots])
    |> validate_required([:name, :version, :roots])
    |> validate_length(:name, max: 100)
    |> validate_length(:version, max: 50)
    |> validate_format(:name, ~r/\A[[:print:]]+\z/u)
    |> validate_format(:version, ~r/\A[[:print:]]+\z/u)
    |> validate_change(:roots, &root_names/2)
    |> put_change(:last_seen_at, now)
  end

  @doc "That a principal approved it."
  def approval_changeset(service, principal_id, now),
    do: change(service, approved_at: now, approved_by: principal_id)

  @doc "That a principal revoked it."
  def revocation_changeset(service, principal_id, now),
    do: change(service, revoked_at: now, revoked_by: principal_id)

  defp root_names(:roots, names) do
    if Enum.count_until(names, 101) <= 100 and
         Enum.all?(names, &(&1 =~ ~r/\A[[:print:]]{1,255}\z/u)),
       do: [],
       else: [roots: "are not the names of folders"]
  end
end
