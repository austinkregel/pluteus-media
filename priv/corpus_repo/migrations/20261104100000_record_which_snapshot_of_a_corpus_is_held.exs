defmodule Pluteus.Corpus.Repo.Migrations.RecordWhichSnapshotOfACorpusIsHeld do
  use Ecto.Migration

  def change do
    create table(:corpus_snapshots) do
      add :corpus, :text, null: false
      add :stated_on, :date, null: false
      add :state, :text, null: false
      add :files, :map, null: false, default: %{}
      add :refused_because, :text
      add :imported_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:corpus_snapshots, [:corpus, :stated_on])

    create constraint(:corpus_snapshots, :snapshot_state_is_known,
             check: "state IN ('fetching', 'verified', 'imported', 'refused')"
           )

    create constraint(:corpus_snapshots, :a_refusal_says_why,
             check: "(state = 'refused') = (refused_because IS NOT NULL)"
           )

    create constraint(:corpus_snapshots, :an_import_says_when,
             check: "(state = 'imported') = (imported_at IS NOT NULL)"
           )
  end
end
