defmodule Pluteus.Repo.Migrations.PositionAnIssueWithinItsSerial do
  use Ecto.Migration

  def up do
    create table(:work_inspirations, primary_key: false) do
      add :inspiration_id, references(:works, type: :uuid, on_delete: :nothing), null: false
      add :inspired_id, references(:works, type: :uuid, on_delete: :nothing), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:work_inspirations, [:inspiration_id, :inspired_id])
    create index(:work_inspirations, [:inspired_id])

    create constraint(:work_inspirations, :a_work_is_not_its_own_inspiration,
             check: "inspiration_id <> inspired_id"
           )

    execute """
    CREATE TRIGGER record_catalog_write
      AFTER INSERT OR UPDATE OR DELETE ON work_inspirations
      FOR EACH ROW EXECUTE FUNCTION
        record_catalog_write('{inspiration_id,inspired_id}', '{inspiration_id,inspired_id}');
    """

    execute """
    CREATE FUNCTION reject_inspiring_whole_part() RETURNS trigger AS $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM work_inspirations
        WHERE inspiration_id = NEW.whole_id AND inspired_id = NEW.part_id
      ) THEN
        RAISE EXCEPTION
          'work % is an inspiration for work %; their structure is at manifestation level',
          NEW.whole_id, NEW.part_id
          USING ERRCODE = '23514';
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE TRIGGER work_part_is_not_inspiration
      BEFORE INSERT OR UPDATE ON work_parts
      FOR EACH ROW EXECUTE FUNCTION reject_inspiring_whole_part();
    """

    execute """
    CREATE FUNCTION reject_whole_part_inspiration() RETURNS trigger AS $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM work_parts
        WHERE whole_id = NEW.inspiration_id AND part_id = NEW.inspired_id
      ) THEN
        RAISE EXCEPTION
          'work % already has work % as a part; it cannot also be its inspiration',
          NEW.inspiration_id, NEW.inspired_id
          USING ERRCODE = '23514';
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE TRIGGER inspiration_is_not_work_part
      BEFORE INSERT OR UPDATE ON work_inspirations
      FOR EACH ROW EXECUTE FUNCTION reject_whole_part_inspiration();
    """

    create table(:serial_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :serial_work_id, references(:res, type: :uuid, on_delete: :nothing)
      add :serial_manifestation_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:serial_keys, :a_serial_key_names_both_or_neither,
             check: "num_nulls(serial_work_id, serial_manifestation_id) IN (0, 2)"
           )
  end

  def down do
    drop table(:serial_keys)

    execute "DROP TRIGGER inspiration_is_not_work_part ON work_inspirations"
    execute "DROP FUNCTION reject_whole_part_inspiration()"
    execute "DROP TRIGGER work_part_is_not_inspiration ON work_parts"
    execute "DROP FUNCTION reject_inspiring_whole_part()"
    execute "DROP TRIGGER record_catalog_write ON work_inspirations"

    drop table(:work_inspirations)
  end
end
