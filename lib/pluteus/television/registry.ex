defmodule Pluteus.Television.Registry do
  @moduledoc "The television contract's endpoint groups and credential policy."

  alias Pluteus.Registry

  @source "television"

  @doc "The endpoint groups the deployment projects."
  @spec projected_endpoints() :: [String.t()]
  def projected_endpoints, do: Map.fetch!(fetch("projected_endpoints"), "groups")

  @doc "Whether a television holds one credential or several."
  @spec credentials_per_device() :: String.t()
  def credentials_per_device, do: Map.fetch!(policy(), "credentials_per_device")

  @doc "What kind of credential a television holds once enrolled."
  @spec credential_kind() :: String.t()
  def credential_kind, do: Map.fetch!(policy(), "credential_kind")

  @doc "How a television is enrolled."
  @spec enrolment() :: String.t()
  def enrolment, do: Map.fetch!(policy(), "enrolment")

  @doc "The API version string the deployment declares."
  @spec projected_api_version() :: String.t()
  def projected_api_version, do: Map.fetch!(registry(), "projected_api_version")

  defp policy, do: fetch("credential_policy")

  defp fetch(key), do: Map.fetch!(registry(), key)

  defp registry, do: Registry.read(@source)
end
