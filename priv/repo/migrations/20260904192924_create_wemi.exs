defmodule Pluteus.Repo.Migrations.CreateWemi do
  use Ecto.Migration

  def change do
    create table(:works, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true
      timestamps(type: :utc_datetime_usec)
    end

    create table(:expressions, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :work_id, references(:works, type: :uuid, on_delete: :nothing), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:expressions, [:work_id])

    create table(:manifestations, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true
      timestamps(type: :utc_datetime_usec)
    end

    create table(:items, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :manifestation_id, references(:manifestations, type: :uuid, on_delete: :nothing),
        null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:items, [:manifestation_id])

    create table(:embodiments, primary_key: false) do
      add :expression_id, references(:expressions, type: :uuid, on_delete: :nothing), null: false

      add :manifestation_id, references(:manifestations, type: :uuid, on_delete: :nothing),
        null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:embodiments, [:expression_id, :manifestation_id])
    create index(:embodiments, [:manifestation_id])
  end
end
