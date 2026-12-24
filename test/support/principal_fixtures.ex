defmodule Pluteus.PrincipalFixtures do
  @moduledoc "Devices and the app passwords principals hold on them."

  alias Pluteus.Authorization
  alias Pluteus.Principals
  alias Pluteus.Principals.Device

  @doc "A device a principal is enrolled on, granted everything its role permits."
  @spec a_device(Ecto.UUID.t(), String.t()) :: Device.t()
  def a_device(principal_id, label) do
    {:ok, %{device: device}} =
      Principals.bind_device(principal_id, label, Authorization.grantable())

    device
  end

  @doc "A device with an app password, granted everything."
  @spec an_app_password(Ecto.UUID.t(), String.t()) :: Principals.created()
  def an_app_password(principal_id, label),
    do: a_narrowed_credential(principal_id, label, Authorization.grantable())

  @doc "A device with an app password granted only what is named."
  @spec a_narrowed_credential(Ecto.UUID.t(), String.t(), [atom()]) :: Principals.created()
  def a_narrowed_credential(principal_id, label, granted) do
    {:ok, created} = Principals.create_app_password(principal_id, label, granted)
    created
  end

  @doc "A further principal's app password on an existing device."
  @spec another_credential(Ecto.UUID.t(), Device.t()) :: Principals.created()
  def another_credential(principal_id, %Device{} = device) do
    {:ok, created} =
      Principals.create_app_password_on(device, principal_id, Authorization.grantable())

    created
  end
end
