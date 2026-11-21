defmodule Pluteus.Repo.Migrations.GroupAnIssuerByTheNameStated do
  use Ecto.Migration

  def up do
    # spec-01 Annex A §A.1 makes a release's label the agent who created it, which is
    # LRM-R7, so a label is a collective agent and every release one label issued has to
    # find the same one. A container names its label and nothing else, so the key is the
    # name as stated, in normal form C.
    #
    # A table of its own rather than the artist keys: a label and an artist sharing a name
    # are two agents unless something says they are one, and a shared key would make them
    # one by construction.
    #
    # Recorded by ingest outside the catalog, as the release, artist and time-span keys
    # are. The key is unique, so two placements naming one label serialize on it and join
    # one agent. The reference is to res, which survives a purge as a tombstone.
    create table(:issuer_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :issuer_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end
  end

  def down do
    drop table(:issuer_keys)
  end
end
