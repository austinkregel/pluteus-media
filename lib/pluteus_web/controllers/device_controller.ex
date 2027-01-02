defmodule PluteusWeb.DeviceController do
  @moduledoc "The credentials a principal holds on devices, and their app passwords."

  use PluteusWeb, :controller

  alias Pluteus.Administration
  alias Pluteus.Authorization
  alias Pluteus.Principals
  alias Pluteus.Principals.Device
  alias Pluteus.Repo
  alias PluteusWeb.Problem

  def create(conn, %{"device_id" => _, "label" => _}) do
    invalid(conn, "a device is named when it is first enrolled, not again")
  end

  def create(conn, %{"device_id" => device_id} = params) when is_binary(device_id) do
    principal = conn.assigns.principal

    with {:ok, _uuid} <- Ecto.UUID.cast(device_id),
         {:ok, granted} <- granted(principal, params) do
      enrol_on(conn, principal, Repo.get(Device, device_id), granted)
    else
      :error -> invalid(conn, "device_id is not an identifier")
      {:error, detail} -> invalid(conn, detail)
    end
  end

  def create(conn, %{"label" => label} = params) when is_binary(label) and label != "" do
    principal = conn.assigns.principal

    case granted(principal, params) do
      {:ok, granted} ->
        {:ok, created} = Principals.create_app_password(principal.id, label, granted)
        created(conn, created)

      {:error, detail} ->
        invalid(conn, detail)
    end
  end

  def create(conn, _params), do: invalid(conn, "a device needs a label naming it")

  defp granted(principal, %{"granted" => names}) when is_list(names) do
    case Authorization.grant(principal, names) do
      {:ok, granted} -> {:ok, granted}
      {:error, :empty} -> {:error, "granted names at least one operation"}
      {:error, {:unknown, name}} -> {:error, "#{inspect(name)} is not an operation to grant"}
    end
  end

  defp granted(_principal, %{"granted" => _not_a_list}),
    do: {:error, "granted is a list of operations"}

  defp granted(principal, _unstated), do: {:ok, Authorization.grantable_to(principal)}

  def index(conn, _params) do
    json(conn, %{
      "devices" => Enum.map(Principals.credentials_of(conn.assigns.principal.id), &present/1)
    })
  end

  def delete(conn, %{"id" => id} = params) do
    actor = conn.assigns.principal
    subject = Map.get(params, "principal_id", actor.id)

    case Administration.revoke_credential(actor, id, subject) do
      {:ok, credential} ->
        json(conn, %{"device" => present(Repo.preload(credential, :device))})

      {:error, reason} when reason in [:not_permitted, :no_such_credential] ->
        Problem.send(conn, 404, %{
          type: Problem.type("not-found"),
          title: "not-found",
          detail: "no such device"
        })
    end
  end

  defp enrol_on(conn, _principal, nil, _granted), do: invalid(conn, "no such device")

  defp enrol_on(conn, principal, %Device{} = device, granted) do
    case Principals.create_app_password_on(device, principal.id, granted) do
      {:ok, created} -> created(conn, created)
      {:error, _changeset} -> invalid(conn, "this principal is already enrolled on that device")
    end
  end

  defp created(conn, %{device: device, credential: credential, password: password}) do
    conn
    |> put_status(201)
    |> json(%{
      "device" => present(%{credential | device: device}),
      "app_password" => password
    })
  end

  defp invalid(conn, detail) do
    Problem.send(conn, 400, %{
      type: Problem.type("invalid-request"),
      title: "invalid-request",
      detail: detail
    })
  end

  defp present(credential) do
    %{
      "id" => credential.device_id,
      "label" => credential.device.label,
      "player_number" => credential.device.player_number,
      "bound_at" => credential.bound_at,
      "revoked_at" => credential.revoked_at,
      "holds_app_password" => not is_nil(credential.password_digest),
      "granted" => Enum.map(credential.granted, &to_string/1)
    }
  end
end
