defmodule Pluteus.Repo.Migrations.TakeOnlyWhatCanBeSaidToBeSomething do
  use Ecto.Migration

  # spec-04 §6.3. The category is decided from evidence while the file is still in the
  # inbox (§4.3 moves it out once the deployment takes it).
  #
  # The category is recorded here, not derived again at placement. The evidence is the
  # inbox directory, which the file has left by then. Null means no category was recorded.
  #
  # The `examine` stage: a file the deployment looked at and could not say what it was.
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
