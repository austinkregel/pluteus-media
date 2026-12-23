defmodule Pluteus.Repo.Migrations.KeySourcesAndPlaces do
  use Ecto.Migration

  def change do
    create table(:source_agents, primary_key: false) do
      add :source, :text, primary_key: true
      add :agent_id, references(:res, type: :uuid, on_delete: :nothing), null: false
    end

    create unique_index(:source_agents, [:agent_id])

    create table(:place_keys, primary_key: false) do
      add :geonameid, :integer, primary_key: true
      add :place_id, references(:res, type: :uuid, on_delete: :nothing), null: false
    end

    create unique_index(:place_keys, [:place_id])
  end
end
