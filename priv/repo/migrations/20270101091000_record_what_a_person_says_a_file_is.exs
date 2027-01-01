defmodule Pluteus.Repo.Migrations.RecordWhatAPersonSaysAFileIs do
  use Ecto.Migration

  def change do
    alter table(:acquisitions) do
      add :said_kind, :text
      add :said_by, references(:principals, type: :uuid, on_delete: :nothing)
      add :said_at, :utc_datetime_usec
    end

    create constraint(:acquisitions, :a_said_kind_is_attributed,
             check:
               "(said_kind IS NULL) = (said_by IS NULL) AND (said_kind IS NULL) = (said_at IS NULL)"
           )

    create index(:acquisitions, [:inbox_directory, :inbox_path],
             where: "said_kind IS NOT NULL",
             name: :acquisitions_said_index
           )

    create table(:said_runs, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :kind, :text, null: false
      add :principal_id, references(:principals, type: :uuid, on_delete: :nothing), null: false
      add :total, :integer, null: false
      add :stopped_at, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:said_runs, [:id], where: "finished_at IS NULL", name: :said_runs_open_index)

    create table(:said_files, primary_key: false) do
      add :run_id, references(:said_runs, type: :uuid, on_delete: :delete_all), primary_key: true
      add :position, :integer, primary_key: true

      add :acquisition_id, references(:acquisitions, type: :uuid, on_delete: :delete_all),
        null: false

      add :finding_id, references(:ingest_findings, type: :uuid, on_delete: :nilify_all)
      add :describes, {:array, :uuid}, null: false, default: []
      add :said_at, :utc_datetime_usec
      add :outcome, :text
      add :reason, :text
      add :ended_at, :utc_datetime_usec
    end

    create index(:said_files, [:finding_id])
    create index(:said_files, [:acquisition_id])
    create index(:said_files, [:run_id, :outcome, :position])

    create unique_index(:said_files, [:acquisition_id],
             where: "outcome IS NULL",
             name: :said_files_one_open_per_file_index
           )

    create index(:said_files, [:run_id],
             where: "outcome IS NULL AND said_at IS NOT NULL",
             name: :said_files_said_index
           )

    create constraint(:said_files, :an_outcome_is_known,
             check: "outcome IN ('added', 'refused', 'left')"
           )

    create constraint(:said_files, :an_outcome_has_its_moment,
             check: "(outcome IS NULL) = (ended_at IS NULL)"
           )

    create constraint(:said_files, :a_refusal_has_a_reason,
             check: "(outcome IS NOT DISTINCT FROM 'refused') = (reason IS NOT NULL)"
           )
  end
end
