defmodule Pluteus.Repo.Migrations.CreateLifecycle do
  use Ecto.Migration

  def change do
    create table(:recyclings, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :root_id, references(:res, type: :uuid, on_delete: :nothing), null: false

      add :recycled_by, references(:principals, type: :uuid, on_delete: :nothing), null: false

      add :recycled_at, :utc_datetime_usec, null: false
      add :purge_after, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:recyclings, [:purge_after])

    create constraint(:recyclings, :purge_follows_recycling, check: "purge_after > recycled_at")

    create table(:recycled_res, primary_key: false) do
      add :res_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :recycling_id, references(:recyclings, type: :uuid, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:recycled_res, [:recycling_id])

    create table(:tombstones, primary_key: false) do
      add :kind, :string, null: false

      add :purged_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    alter table(:tombstones) do
      add :res_id,
          references(:res,
            type: :uuid,
            column: :id,
            with: [kind: :kind],
            on_delete: :nothing
          ),
          primary_key: true
    end
  end
end
