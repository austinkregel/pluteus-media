defmodule Pluteus.Principals do
  @moduledoc """
  Reads and writes over the identities that use the system.

  Nothing outside this module refers to an `(issuer, subject)` composite. Every
  reference is to the principal's locally minted identifier (§10.1).
  """

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Pluteus.Authorization
  alias Pluteus.Catalog.Res
  alias Pluteus.Principals.AppPassword
  alias Pluteus.Principals.Device
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Principals.Identity
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo

  @doc """
  Mints a principal under a role.

  Pass `:person_id` to link it to the person it corresponds to. Leave it out for a
  principal with no person, such as the deployment itself.
  """
  @spec create_principal(map()) :: {:ok, Principal.t()} | {:error, Ecto.Changeset.t() | atom()}
  def create_principal(attrs) do
    Multi.new()
    |> Multi.run(:person_kind, fn repo, _changes -> person_kind(repo, attrs[:person_id]) end)
    |> Multi.insert(:principal, fn %{person_kind: person_kind} ->
      Principal.changeset(%Principal{}, put_person_kind(attrs, person_kind))
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{principal: principal}} -> {:ok, principal}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Records that a provider knows this principal by an `(issuer, subject)` pair.

  A principal may hold several.
  """
  @spec bind_identity(Ecto.UUID.t(), String.t(), String.t()) ::
          {:ok, Identity.t()} | {:error, Ecto.Changeset.t()}
  def bind_identity(principal_id, issuer, subject) do
    %Identity{}
    |> Identity.changeset(%{principal_id: principal_id, issuer: issuer, subject: subject})
    |> Repo.insert()
  end

  @doc """
  Moves the bindings of a subject from one issuer to another (§10.1).
  """
  @spec rebind_issuer(String.t(), String.t(), String.t()) :: non_neg_integer()
  def rebind_issuer(old_issuer, new_issuer, subject) do
    {count, _} =
      Repo.update_all(
        from(i in Identity, where: i.issuer == ^old_issuer and i.subject == ^subject),
        set: [issuer: new_issuer, updated_at: DateTime.utc_now()]
      )

    count
  end

  @doc """
  The principal an identity the provider has admitted belongs to, created as a
  Member the first time the identity arrives (spec-06 §6.1).

  When two first arrivals collide on a unique constraint, the identity is looked for
  again: it is found where both were one person's, and otherwise takes the next free
  username.
  """
  @spec admit(String.t(), String.t()) :: Principal.t()
  def admit(issuer, subject) do
    case principal_for(issuer, subject) do
      %Principal{} = principal -> principal
      nil -> first_arrival(issuer, subject)
    end
  end

  defp first_arrival(issuer, subject) do
    case Repo.transaction(fn -> create_member(issuer, subject) end) do
      {:ok, principal} -> principal
      {:error, :taken} -> admit(issuer, subject)
    end
  end

  defp create_member(issuer, subject) do
    with {:ok, principal} <-
           create_principal(%{role: "member", username: free_username(subject)}),
         {:ok, _identity} <- bind_identity(principal.id, issuer, subject) do
      principal
    else
      {:error, changeset} ->
        if taken?(changeset),
          do: Repo.rollback(:taken),
          else: raise(Ecto.InvalidChangesetError, action: :insert, changeset: changeset)
    end
  end

  # The part of the subject before `@`, numbered from 2 where taken. The name is truncated
  # to leave four characters for the number.
  defp free_username(subject) do
    name =
      case subject |> String.split("@") |> hd() |> String.replace(~r/\s/u, "") do
        "" -> "member"
        stated -> String.slice(stated, 0, Principal.longest_username() - 4)
      end

    taken =
      MapSet.new(
        Repo.all(
          from p in Principal,
            where: fragment("starts_with(lower(?), lower(?))", p.username, ^name),
            select: fragment("lower(?)", p.username)
        )
      )

    [name]
    |> Stream.concat(Stream.map(Stream.iterate(2, &(&1 + 1)), &"#{name}#{&1}"))
    |> Enum.find(&(String.downcase(&1) not in taken))
  end

  defp taken?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn {_field, {_message, opts}} -> opts[:constraint] == :unique end)
  end

  @doc """
  The principal a provider's `(issuer, subject)` pair names, if any.
  """
  @spec principal_for(String.t(), String.t()) :: Principal.t() | nil
  def principal_for(issuer, subject) do
    Repo.one(
      from p in Principal,
        join: i in Identity,
        on: i.principal_id == p.id,
        where: i.issuer == ^issuer and i.subject == ^subject
    )
  end

  @spec get_principal(Ecto.UUID.t()) :: Principal.t() | nil
  def get_principal(id), do: Repo.get(Principal, id)

  @doc """
  Gives a principal another username.
  """
  @spec change_username(Principal.t(), String.t()) ::
          {:ok, Principal.t()} | {:error, Ecto.Changeset.t()}
  def change_username(%Principal{} = principal, username) do
    principal |> Principal.username_changeset(%{username: username}) |> Repo.update()
  end

  @doc """
  The person each of many principals is, where one is recorded.

  A principal with no person recorded is absent from the answer.
  """
  @spec people([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Ecto.UUID.t()}
  def people([]), do: %{}

  def people(principal_ids) do
    Map.new(
      Repo.all(
        from p in Principal,
          where: p.id in ^principal_ids and not is_nil(p.person_id),
          select: {p.id, p.person_id}
      )
    )
  end

  @doc """
  The deployment's own principal, minted at onboarding (spec-06 §6.5). Raises where there
  is none.
  """
  @spec system!() :: Principal.t()
  def system!, do: Repo.get_by!(Principal, role: "system")

  @doc """
  Whether an `(issuer, subject)` pair currently authenticates as the principal.
  """
  @spec authenticates_as?({String.t(), String.t()}, Ecto.UUID.t()) :: boolean()
  def authenticates_as?({issuer, subject}, principal_id) do
    case principal_for(issuer, subject) do
      %Principal{id: ^principal_id} -> true
      _other -> false
    end
  end

  @doc """
  Enrols a principal on a new device, taking a credential on it (spec-06 §4).

  `granted` is §4.2's recorded grant and has no default; pass
  `Pluteus.Authorization.grantable_to/1` for everything the role permits.
  """
  @spec bind_device(Ecto.UUID.t(), String.t(), [atom()], DateTime.t()) ::
          {:ok, %{device: Device.t(), credential: DeviceCredential.t()}}
          | {:error, Ecto.Changeset.t()}
  def bind_device(principal_id, label, granted, now \\ DateTime.utc_now()) do
    Multi.new()
    |> Multi.insert(:device, Device.changeset(%Device{}, %{label: label}))
    |> Multi.insert(:credential, fn %{device: device} ->
      credential_changeset(device.id, principal_id, granted, nil, now)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{device: device, credential: credential}} ->
        {:ok, %{device: device, credential: credential}}

      {:error, _step, changeset, _changes} ->
        {:error, changeset}
    end
  end

  @doc """
  Takes a further credential on a device that already exists (spec-06 §4.1). The label
  belongs to the device, so none is given.
  """
  @spec bind_credential(Ecto.UUID.t(), Ecto.UUID.t(), [atom()], DateTime.t()) ::
          {:ok, DeviceCredential.t()} | {:error, Ecto.Changeset.t()}
  def bind_credential(principal_id, device_id, granted, now \\ DateTime.utc_now()) do
    device_id
    |> credential_changeset(principal_id, granted, nil, now)
    |> Repo.insert()
  end

  @doc """
  The device a browser is, for one principal (spec-06 §4.1).

  A browser profile is a device, which the principal must hold a credential on
  ([spec-01] §11.4). The credential holds no app password: a browser authenticates
  through the proxy.

  `claimed` is the device the browser names, taken as given. The principal's credential
  on it is used, or one is taken if none exists.

  A revoked credential is reported as `{:revoked, device}` and is not replaced.
  """
  @spec device_for_browser(Principal.t(), Ecto.UUID.t() | nil, String.t()) ::
          {:ok, Device.t()} | {:revoked, Device.t()}
  def device_for_browser(%Principal{} = principal, claimed, label) do
    case claimed && Repo.get(Device, claimed) do
      nil -> mint_browser(principal, label)
      device -> credential_for_browser(principal, device)
    end
  end

  defp credential_for_browser(principal, device) do
    case credential_on(principal.id, device.id) do
      %DeviceCredential{revoked_at: nil} ->
        {:ok, device}

      %DeviceCredential{} ->
        {:revoked, device}

      nil ->
        {:ok, _credential} =
          bind_credential(principal.id, device.id, Authorization.grantable_to(principal))

        {:ok, device}
    end
  end

  defp mint_browser(principal, label) do
    {:ok, %{device: device}} =
      bind_device(principal.id, label, Authorization.grantable_to(principal))

    {:ok, device}
  end

  @doc """
  Enrols a principal on a new device with an app password of its own (spec-07 §3.2).

  `label` is what the principal calls it, and names the device. The app password is in
  the answer.
  """
  @spec create_app_password(Ecto.UUID.t(), String.t(), [atom()], DateTime.t()) ::
          {:ok, created()} | {:error, Ecto.Changeset.t()}
  def create_app_password(principal_id, label, granted, now \\ DateTime.utc_now()) do
    password = AppPassword.generate()

    Multi.new()
    |> Multi.insert(:device, Device.changeset(%Device{}, %{label: label}))
    |> Multi.insert(:credential, fn %{device: device} ->
      credential_changeset(device.id, principal_id, granted, password, now)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{device: device, credential: credential}} ->
        {:ok, %{device: device, credential: credential, password: password}}

      {:error, _step, changeset, _changes} ->
        {:error, changeset}
    end
  end

  @doc """
  Gives a principal an app password on a device that already exists (spec-06 §4.1).
  """
  @spec create_app_password_on(Device.t(), Ecto.UUID.t(), [atom()], DateTime.t()) ::
          {:ok, created()} | {:error, Ecto.Changeset.t()}
  def create_app_password_on(
        %Device{} = device,
        principal_id,
        granted,
        now \\ DateTime.utc_now()
      ) do
    password = AppPassword.generate()

    device.id
    |> credential_changeset(principal_id, granted, password, now)
    |> Repo.insert()
    |> case do
      {:ok, credential} -> {:ok, %{device: device, credential: credential, password: password}}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @typedoc """
  A credential and the app password it was created with.
  """
  @type created :: %{
          device: Device.t(),
          credential: DeviceCredential.t(),
          password: String.t()
        }

  @typedoc """
  Who an app is signed in as, and by which credential.
  """
  @type signed_in :: %{
          principal: Principal.t(),
          device: Device.t(),
          credential: DeviceCredential.t()
        }

  @doc """
  Who an app password presented whole belongs to, or `:invalid` where no credential of a
  serving principal holds it (spec-07 §3.2).
  """
  @spec for_app_password(String.t()) :: {:ok, signed_in()} | {:error, :invalid}
  def for_app_password(password) when is_binary(password) do
    password
    |> AppPassword.digest()
    |> then(&from(c in holding_passwords(), where: c.password_digest == ^&1))
    |> Repo.one()
    |> signed_in()
  end

  @doc """
  Who a username and an app password belong to, the app password either whole or as the
  token `md5(password + salt)` made from it. `:invalid` where they belong to nobody
  serving (spec-07 §6.1).

  A token does not name its app password, so each password held is checked.
  """
  @spec for_username(
          String.t(),
          {:password, String.t()} | {:token, token :: String.t(), salt :: String.t()}
        ) :: {:ok, signed_in()} | {:error, :invalid}
  def for_username(username, proof) do
    from([_c, p] in holding_passwords(),
      where: fragment("lower(?) = lower(?)", p.username, ^username)
    )
    |> Repo.all()
    |> Enum.find(&proved?(&1, proof))
    |> signed_in()
  end

  defp proved?(credential, {:password, password}),
    do: AppPassword.presented?(credential, password)

  defp proved?(credential, {:token, token, salt}),
    do: AppPassword.token?(credential, token, salt)

  defp signed_in(nil), do: {:error, :invalid}

  defp signed_in(%DeviceCredential{principal: principal, device: device} = credential),
    do: {:ok, %{principal: principal, device: device, credential: credential}}

  # A revoked credential holds no app password, and a retired principal signs in nowhere.
  defp holding_passwords do
    from c in DeviceCredential,
      join: p in assoc(c, :principal),
      join: d in assoc(c, :device),
      where: not is_nil(c.password_digest) and is_nil(p.retired_at),
      preload: [principal: p, device: d]
  end

  @doc """
  Every app password a principal may sign in with, as the credentials holding them, the
  latest first.
  """
  @spec app_passwords_of(Ecto.UUID.t()) :: [DeviceCredential.t()]
  def app_passwords_of(principal_id) do
    Repo.all(
      from c in holding_passwords(),
        where: c.principal_id == ^principal_id,
        order_by: [desc: c.bound_at]
    )
  end

  defp credential_changeset(device_id, principal_id, granted, password, now) do
    DeviceCredential.changeset(%DeviceCredential{}, %{
      device_id: device_id,
      principal_id: principal_id,
      granted: granted,
      password_digest: password && AppPassword.digest(password),
      password_sealed: password && AppPassword.seal(password, device_id, principal_id),
      bound_at: now
    })
  end

  @doc """
  Every credential a principal holds, its device preloaded (criterion 55).
  """
  @spec credentials_of(Ecto.UUID.t()) :: [DeviceCredential.t()]
  def credentials_of(principal_id) do
    Repo.all(
      from c in DeviceCredential,
        where: c.principal_id == ^principal_id,
        order_by: c.bound_at,
        preload: [:device]
    )
  end

  @doc """
  Every device a principal holds a credential on, revoked credentials included.
  """
  @spec devices_of(Ecto.UUID.t()) :: [Device.t()]
  def devices_of(principal_id) do
    Repo.all(
      from d in Device,
        join: c in DeviceCredential,
        on: c.device_id == d.id,
        where: c.principal_id == ^principal_id,
        order_by: c.bound_at
    )
  end

  @doc """
  One principal's credential on one device, or nil.
  """
  @spec credential_on(Ecto.UUID.t(), Ecto.UUID.t()) :: DeviceCredential.t() | nil
  def credential_on(principal_id, device_id) do
    Repo.get_by(DeviceCredential, principal_id: principal_id, device_id: device_id)
  end

  @doc """
  Every `(issuer, subject)` pair bound to a principal.
  """
  @spec identities_of(Ecto.UUID.t()) :: [Identity.t()]
  def identities_of(principal_id) do
    Repo.all(from i in Identity, where: i.principal_id == ^principal_id)
  end

  defp person_kind(_repo, nil), do: {:ok, nil}

  defp person_kind(repo, person_id) do
    case repo.get(Res, person_id) do
      nil -> {:error, :no_such_res}
      %Res{kind: kind} -> {:ok, kind}
    end
  end

  defp put_person_kind(attrs, nil), do: attrs
  defp put_person_kind(attrs, person_kind), do: Map.put(attrs, :person_kind, person_kind)
end
