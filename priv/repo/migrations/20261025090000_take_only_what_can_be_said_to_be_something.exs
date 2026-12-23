defmodule Pluteus.Repo.Migrations.TakeOnlyWhatCanBeSaidToBeSomething do
  use Ecto.Migration

  def change do
    alter table(:acquisitions) do
      add :category, :string
    end

    drop constraint(:ingest_findings, :stage_must_be_known)

    create constraint(:ingest_findings, :stage_must_be_known,
             check:
               "stage IN ('acquire', 'examine', 'identify', 'place', 'normalize', 'analyse', 'purge', 'credit')"
           )
  end
end
