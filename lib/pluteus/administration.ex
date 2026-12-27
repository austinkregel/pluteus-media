defmodule Pluteus.Administration do
  @moduledoc "The operations an Administrator performs on principals, devices and storage services."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Administration.AuditRecord
  alias Pluteus.Authorization
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.Recycling
  alias Pluteus.Principals
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Service

  @doc "Makes a principal an Administrator or a Member."
  @spec set_role(Principal.t(), Ecto.UUID.t(), String.t()) ::
          {:ok, Principal.t()} | {:error, term()}
  def set_role(%Principal{} = actor, principal_id, role) do
    audited(actor, "set_role", principal_id, fn ->
      with :ok <- permit(actor, :set_role),
           :ok <- assignable(role) do
        Principal
        |> Repo.get!(principal_id)
        |> Principal.changeset(%{role: role})
        |> Repo.update()
      end
    end)
  end

  @doc "Retires a principal, removing it from the trust boundary."
  @spec retire_principal(Principal.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Principal.t()} | {:error, term()}
  def retire_principal(%Principal{} = actor, principal_id, now \\ DateTime.utc_now()) do
    audited(actor, "retire_principal", principal_id, fn ->
      with :ok <- permit(actor, :retire_principal) do
        Principal
        |> Repo.get!(principal_id)
        |> Ecto.Changeset.change(retired_at: now)
        |> Repo.update()
      end
    end)
  end

  @doc "Maps a further `(issuer, subject)` onto a principal."
  @spec add_identity(
          Principal.t(),
          Ecto.UUID.t(),
          {String.t(), String.t()},
          {String.t(), String.t()}
        ) ::
          {:ok, term()} | {:error, term()}
  def add_identity(%Principal{} = actor, principal_id, {issuer, subject}, authenticated_as) do
    audited(actor, "add_identity", principal_id, fn ->
      with :ok <- permit_identity(actor, principal_id, authenticated_as) do
        Principals.bind_identity(principal_id, issuer, subject)
      end
    end)
  end

  @doc "Revokes one principal's credential on one device."
  @spec revoke_credential(Principal.t(), Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, DeviceCredential.t()} | {:error, term()}
  def revoke_credential(
        %Principal{} = actor,
        device_id,
        principal_id,
        now \\ DateTime.utc_now()
      ) do
    audited(actor, "revoke_device", principal_id, fn ->
      with :ok <- permit_credential(actor, principal_id),
           %DeviceCredential{} = credential <- Principals.credential_on(principal_id, device_id) do
        credential
        |> DeviceCredential.revocation_changeset(%{revoked_at: now, revoked_by: actor.id})
        |> Repo.update()
      else
        nil -> {:error, :no_such_credential}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @doc "Empties another principal's deletion, destroying its window."
  @spec empty_deletion(Principal.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, map()} | {:error, term()}
  def empty_deletion(%Principal{} = actor, recycling_id, now \\ DateTime.utc_now()) do
    recycling = Repo.get!(Recycling, recycling_id)

    audited(actor, "empty_deletion", recycling.recycled_by, fn ->
      with :ok <- permit(actor, :empty_anothers_deletion) do
        Lifecycle.purge(recycling, now)
      end
    end)
  end

  @doc "Approves a storage service that waits."
  @spec approve_storage_service(Principal.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, term()}
  def approve_storage_service(%Principal{} = actor, service_id, now \\ DateTime.utc_now()) do
    audited(actor, "approve_storage_service", Principals.system!().id, fn ->
      with :ok <- permit(actor, :approve_storage_service),
           do: StorageServices.approve(service_id, actor.id, now)
    end)
  end

  @doc "Revokes a storage service, or refuses one that waits."
  @spec revoke_storage_service(Principal.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, term()}
  def revoke_storage_service(%Principal{} = actor, service_id, now \\ DateTime.utc_now()) do
    audited(actor, "revoke_storage_service", Principals.system!().id, fn ->
      with :ok <- permit(actor, :revoke_storage_service),
           do: StorageServices.revoke(service_id, actor.id, now)
    end)
  end

  @doc "Every audit record, most recent first."
  @spec audit_trail() :: [AuditRecord.t()]
  def audit_trail do
    Repo.all(from a in AuditRecord, order_by: [desc: a.occurred_at, desc: a.inserted_at])
  end

  defp assignable(role) when role in ["administrator", "member"], do: :ok
  defp assignable(_role), do: {:error, :role_not_assignable}

  defp permit(actor, power) do
    if Authorization.may?(actor, power), do: :ok, else: {:error, :not_permitted}
  end

  defp permit_identity(%Principal{} = actor, principal_id, authenticated_as) do
    cond do
      Authorization.may?(actor, :add_identity_to_another) ->
        :ok

      actor.role == "member" and actor.id == principal_id and
          Principals.authenticates_as?(authenticated_as, actor.id) ->
        :ok

      true ->
        {:error, :not_permitted}
    end
  end

  defp permit_credential(%Principal{id: id}, id), do: :ok
  defp permit_credential(actor, _principal_id), do: permit(actor, :revoke_anothers_device)

  defp audited(actor, operation, subject_id, fun) do
    result =
      try do
        fun.()
      rescue
        exception ->
          record!(actor, operation, subject_id, "raised: " <> Exception.message(exception))
          reraise exception, __STACKTRACE__
      end

    case result do
      {:ok, _value} ->
        record!(actor, operation, subject_id, nil)

      {:error, reason} ->
        record!(actor, operation, subject_id, inspect(reason))
    end

    result
  end

  defp record!(actor, operation, subject_id, reason) do
    Repo.insert!(%AuditRecord{
      actor_id: actor.id,
      subject_id: subject_id,
      operation: operation,
      outcome: if(is_nil(reason), do: :succeeded, else: :failed),
      reason: reason,
      occurred_at: DateTime.utc_now()
    })
  end
end
