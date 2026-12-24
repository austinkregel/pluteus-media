defmodule Pluteus.Repo.Migrations.KeepWhatWasChangedTogether do
  use Ecto.Migration

  def change do
    create table(:bulk_changes, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :made_by, references(:principals, type: :uuid), null: false
      add :address, :text, null: false
      add :said, :map, null: false
      add :fields, {:array, :map}, null: false
      add :undone_by, references(:principals, type: :uuid)
      add :undone_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:bulk_changes, :an_undoing_is_attributed,
             check: "(undone_by IS NULL) = (undone_at IS NULL)"
           )

    create constraint(:bulk_changes, :a_change_wrote_something, check: "cardinality(fields) > 0")

    create index(:bulk_changes, [:address, :inserted_at])
  end
end
