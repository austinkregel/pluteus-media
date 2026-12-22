defmodule Pluteus.Matching.Sources do
  @moduledoc "A corpus source as the collective agent it is, found again by its registry name."

  alias Pluteus.Catalog
  alias Pluteus.Matching.Registry
  alias Pluteus.Matching.SourceAgent
  alias Pluteus.Repo

  @doc "The collective agent a corpus is, made where none is yet."
  @spec agent!(String.t()) :: Ecto.UUID.t()
  def agent!(corpus) do
    case Repo.get(SourceAgent, corpus) do
      %SourceAgent{agent_id: agent_id} ->
        agent_id

      nil ->
        {:ok, %{res: agent}} =
          Catalog.create_named_res(:collective_agent, %{
            nomen_string: Registry.name!(corpus),
            provenance: :automatic
          })

        Repo.insert!(%SourceAgent{source: corpus, agent_id: agent.id})
        agent.id
    end
  end
end
