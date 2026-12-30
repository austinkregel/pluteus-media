defmodule Pluteus.Repo.Migrations.LetAStorageServiceSendSound do
  use Ecto.Migration

  def up do
    alter table(:storage_readings) do
      add :kind, :text, null: false, default: "digest"
      add :arrived_at, :utc_datetime_usec
      add :sent, :bigint
    end

    execute "ALTER TABLE storage_readings ALTER COLUMN kind DROP DEFAULT"
    execute "ALTER TABLE storage_readings DROP CONSTRAINT storage_readings_pkey"
    execute "ALTER TABLE storage_readings ADD PRIMARY KEY (asset_id, kind)"

    create constraint(:storage_readings, :only_sound_arrives,
             check:
               "(arrived_at IS NULL) = (sent IS NULL) " <>
                 "AND (arrived_at IS NULL OR (kind = 'audio' AND lease IS NULL AND outcome IS NULL))"
           )
  end

  def down do
    execute "DELETE FROM storage_readings WHERE kind <> 'digest'"
    drop constraint(:storage_readings, :only_sound_arrives)
    execute "ALTER TABLE storage_readings DROP CONSTRAINT storage_readings_pkey"
    execute "ALTER TABLE storage_readings ADD PRIMARY KEY (asset_id)"

    alter table(:storage_readings) do
      remove :kind
      remove :arrived_at
      remove :sent
    end
  end
end
