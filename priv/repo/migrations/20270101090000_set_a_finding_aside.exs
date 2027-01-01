defmodule Pluteus.Repo.Migrations.SetAFindingAside do
  use Ecto.Migration

  def change do
    alter table(:ingest_findings) do
      add :set_aside_at, :utc_datetime_usec
      add :set_aside_by, references(:principals, type: :uuid, on_delete: :nothing)
      add :reopened_at, :utc_datetime_usec
      add :reopened_by, references(:principals, type: :uuid, on_delete: :nothing)
    end

    create constraint(:ingest_findings, :setting_aside_is_attributed,
             check: "(set_aside_at IS NULL) = (set_aside_by IS NULL)"
           )

    create constraint(:ingest_findings, :reopening_is_attributed,
             check: "(reopened_at IS NULL) = (reopened_by IS NULL)"
           )

    create constraint(:ingest_findings, :a_finding_set_aside_is_not_reopened,
             check: "set_aside_at IS NULL OR reopened_at IS NULL"
           )
  end
end
