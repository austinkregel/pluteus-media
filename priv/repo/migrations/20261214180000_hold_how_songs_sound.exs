defmodule Pluteus.Repo.Migrations.HoldHowSongsSound do
  use Ecto.Migration

  def change do
    execute "CREATE EXTENSION IF NOT EXISTS vector", "DROP EXTENSION vector"

    create table(:sound_indexes, primary_key: false) do
      add :tool_version_id, references(:tool_versions, type: :uuid, on_delete: :nothing),
        primary_key: true

      add :spread, {:array, :float}, null: false
      add :songs, :integer, null: false

      add :layout, {:array, :map}, null: false
      add :measured, :integer, null: false
      add :latest_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create table(:sound_vectors, primary_key: false) do
      add :tool_version_id,
          references(:sound_indexes,
            column: :tool_version_id,
            type: :uuid,
            on_delete: :delete_all
          ),
          primary_key: true

      add :track_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true
      add :vector, :vector, null: false
    end

    create index(:sound_vectors, [:track_id])
  end
end
