defmodule Pluteus.Household do
  @moduledoc "The household: its trust boundary, and the collective agent that names it."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Household.TrustBoundary
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo

  @doc "Links the trust boundary to the collective agent the household is in the catalog."
  @spec link(Ecto.UUID.t()) :: {:ok, TrustBoundary.t()} | {:error, term()}
  def link(collective_agent_id) do
    case Repo.get(Res, collective_agent_id) do
      nil ->
        {:error, :no_such_res}

      %Res{kind: kind} ->
        boundary()
        |> TrustBoundary.changeset(%{
          collective_agent_id: collective_agent_id,
          collective_agent_kind: kind
        })
        |> Repo.insert_or_update()
    end
  end

  @doc "The household's name, resolved from the collective agent's nomens."
  @spec name(Profile.t()) :: {:ok, String.t()} | :unnamed
  def name(%Profile{} = profile) do
    case boundary() do
      %TrustBoundary{collective_agent_id: nil} ->
        :unnamed

      %TrustBoundary{collective_agent_id: id} ->
        {:ok, Resolution.resolve(id, profile).nomen_string}
    end
  end

  @doc "The principals currently inside the trust boundary."
  @spec members() :: [Principal.t()]
  def members do
    Repo.all(
      from p in Principal,
        where: p.role in ["administrator", "member"] and is_nil(p.retired_at)
    )
  end

  @spec boundary() :: TrustBoundary.t()
  def boundary do
    Repo.get(TrustBoundary, true) || %TrustBoundary{singleton: true}
  end
end
