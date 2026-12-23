defmodule Pluteus.Repo.Migrations.AdoptFilesInALibraryRoot do
  use Ecto.Migration

  def up do
    alter table(:acquisitions) do
      add :root, :string
      add :mtime, :bigint
    end

    drop index(:acquisitions, [:inbox_path], name: :acquisitions_one_in_progress_per_path_index)

    create unique_index(:acquisitions, ["coalesce(root, '')", :inbox_path],
             where: "inbox_released_at IS NULL",
             name: :acquisitions_one_in_progress_per_path_index
           )

    create index(:acquisitions, [:root, :inbox_directory])

    create constraint(:acquisitions, :a_library_acquisition_records_its_modification_time,
             check: "root IS NULL OR state IN ('recorded', 'vanished') OR mtime IS NOT NULL"
           )

    create table(:library_sightings, primary_key: false) do
      add :root, :string, primary_key: true
      add :path, :text, primary_key: true
      add :size, :bigint, null: false
      add :mtime, :bigint, null: false
      add :seen_at, :utc_datetime_usec, null: false
    end
  end

  def down do
    drop table(:library_sightings)

    drop constraint(:acquisitions, :a_library_acquisition_records_its_modification_time)
    drop index(:acquisitions, [:root, :inbox_directory])
    drop index(:acquisitions, [:inbox_path], name: :acquisitions_one_in_progress_per_path_index)

    create unique_index(:acquisitions, [:inbox_path],
             where: "inbox_released_at IS NULL",
             name: :acquisitions_one_in_progress_per_path_index
           )

    alter table(:acquisitions) do
      remove :mtime
      remove :root
    end
  end
end
