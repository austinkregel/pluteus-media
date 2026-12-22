defmodule Pluteus.Onboarding do
  @moduledoc "Establishes a deployment's first Administrator from a one-time console secret."

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Pluteus.Household
  alias Pluteus.Household.TrustBoundary
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo

  @doc "Issues a one-time secret and stores its digest, while the deployment has no Administrator."
  @spec prepare(DateTime.t()) :: {:ok, String.t()} | {:error, :already_onboarded}
  def prepare(now \\ DateTime.utc_now()) do
    if onboarded?() do
      {:error, :already_onboarded}
    else
      secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

      {:ok, _boundary} =
        Household.boundary()
        |> TrustBoundary.changeset(%{
          onboarding_secret_digest: digest(secret),
          onboarding_issued_at: now
        })
        |> Repo.insert_or_update()

      {:ok, secret}
    end
  end

  @doc "Writes a fresh secret to the console at start, while onboarding is open."
  @spec announce() :: :ok
  def announce do
    case prepare() do
      {:ok, secret} ->
        Logger.warning(
          "No Administrator exists. POST this one-time secret to /onboarding while " <>
            "signed in through the proxy to become the first Administrator: #{secret}"
        )

      {:error, :already_onboarded} ->
        :ok
    end
  end

  @doc "Makes the claimant the first Administrator and mints the System principal."
  @spec claim(String.t(), {String.t(), String.t()}) ::
          {:ok, %{administrator: Principal.t(), system: Principal.t()}} | {:error, atom()}
  def claim(secret, {issuer, subject}) do
    Repo.transaction(fn ->
      with :ok <- still_open(),
           :ok <- secret_matches(secret),
           {:ok, administrator} <- promote(Principals.admit(issuer, subject)),
           {:ok, system} <- system() do
        {:ok, _boundary} =
          Household.boundary()
          |> TrustBoundary.changeset(%{onboarding_secret_digest: nil})
          |> Repo.update()

        %{administrator: administrator, system: system}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @spec onboarded?() :: boolean()
  def onboarded?, do: Repo.exists?(from p in Principal, where: p.role == "administrator")

  defp promote(%Principal{} = principal) do
    principal |> Principal.changeset(%{role: "administrator"}) |> Repo.update()
  end

  defp system do
    case Repo.get_by(Principal, role: "system") do
      nil -> Principals.create_principal(%{role: "system"})
      %Principal{} = system -> {:ok, system}
    end
  end

  defp still_open do
    if onboarded?(), do: {:error, :already_onboarded}, else: :ok
  end

  defp secret_matches(secret) do
    case Household.boundary() do
      %TrustBoundary{onboarding_secret_digest: stored} when is_binary(stored) ->
        if Plug.Crypto.secure_compare(stored, digest(secret)),
          do: :ok,
          else: {:error, :wrong_secret}

      %TrustBoundary{} ->
        {:error, :no_secret_issued}
    end
  end

  defp digest(secret), do: :sha256 |> :crypto.hash(secret) |> Base.encode16(case: :lower)
end
