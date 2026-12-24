defmodule Pluteus.Release do
  @moduledoc "Prepares a deployment's databases and volumes before the server starts."

  alias Ecto.Migrator
  alias Pluteus.Storage.Mount

  @doc "Creates and migrates every database, marking the volumes where the catalogue is new."
  @spec prepare() :: :ok
  def prepare do
    {:ok, _started} = Application.ensure_all_started(:ssl)
    :ok = Application.ensure_loaded(:pluteus)

    repos = Application.fetch_env!(:pluteus, :ecto_repos)

    Enum.each(repos, &create!/1)
    if new?(Pluteus.Repo), do: :ok = Mount.mark!()
    Enum.each(repos, &migrate!/1)
  end

  @doc "Whether a database has run no migration."
  @spec new?(module()) :: boolean()
  def new?(repo) do
    {:ok, versions, _started} = Migrator.with_repo(repo, &Migrator.migrated_versions/1)
    versions == []
  end

  defp create!(repo) do
    case repo.__adapter__().storage_up(repo.config()) do
      :ok -> :ok
      {:error, :already_up} -> :ok
      {:error, reason} -> raise "#{inspect(repo)}'s database was not created: #{inspect(reason)}"
    end
  end

  defp migrate!(repo) do
    {:ok, _versions, _started} = Migrator.with_repo(repo, &Migrator.run(&1, :up, all: true))
    :ok
  end
end
