defmodule Pluteus.Repo.Migrations.HoldAPositionByItsLivePart do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE manifestation_parts DROP CONSTRAINT one_part_per_position"
    create index(:manifestation_parts, [:whole_id, :position])

    execute """
    CREATE FUNCTION one_part_per_position() RETURNS trigger AS $$
    DECLARE
      subject uuid;
      placed record;
    BEGIN
      IF TG_TABLE_NAME = 'recycled_res' THEN
        subject := OLD.res_id;
      ELSE
        subject := NEW.part_id;
      END IF;

      FOR placed IN
        SELECT whole_id, position FROM manifestation_parts
         WHERE part_id = subject AND position IS NOT NULL
         ORDER BY whole_id
      LOOP
        PERFORM 1 FROM manifestations WHERE id = placed.whole_id FOR NO KEY UPDATE;

        IF (
          SELECT count(*)
            FROM manifestation_parts p
           WHERE p.whole_id = placed.whole_id
             AND p.position = placed.position
             AND NOT EXISTS (SELECT 1 FROM recycled_res b WHERE b.res_id = p.part_id)
        ) > 1 THEN
          RAISE EXCEPTION 'manifestation % has more than one live part at position %',
            placed.whole_id, placed.position
            USING ERRCODE = '23505', CONSTRAINT = 'one_part_per_position';
        END IF;
      END LOOP;

      RETURN NULL;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE CONSTRAINT TRIGGER one_part_per_position
      AFTER INSERT OR UPDATE OF whole_id, part_id, position ON manifestation_parts
      DEFERRABLE INITIALLY DEFERRED
      FOR EACH ROW EXECUTE FUNCTION one_part_per_position();
    """

    execute """
    CREATE CONSTRAINT TRIGGER one_part_per_position_on_restoration
      AFTER DELETE ON recycled_res
      DEFERRABLE INITIALLY DEFERRED
      FOR EACH ROW EXECUTE FUNCTION one_part_per_position();
    """
  end

  def down do
    execute "DROP TRIGGER one_part_per_position_on_restoration ON recycled_res"
    execute "DROP TRIGGER one_part_per_position ON manifestation_parts"
    execute "DROP FUNCTION one_part_per_position()"

    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM (#{shared_by_recycled_parts()}) s) THEN
        PERFORM set_config(
          'pluteus.actor',
          (SELECT id::text FROM principals WHERE role = 'system'),
          true
        );

        UPDATE manifestation_parts p
           SET position = NULL,
               updated_at = now() AT TIME ZONE 'utc'
          FROM (#{shared_by_recycled_parts()}) s
         WHERE p.whole_id = s.whole_id AND p.part_id = s.part_id;
      END IF;
    END $$;
    """

    drop index(:manifestation_parts, [:whole_id, :position])

    execute """
    ALTER TABLE manifestation_parts
      ADD CONSTRAINT one_part_per_position UNIQUE (whole_id, position)
      DEFERRABLE INITIALLY DEFERRED
    """
  end

  defp shared_by_recycled_parts do
    """
    SELECT ranked.whole_id, ranked.part_id
      FROM (SELECT p.whole_id,
                   p.part_id,
                   row_number() OVER (
                     PARTITION BY p.whole_id, p.position
                     ORDER BY b.res_id IS NOT NULL, b.inserted_at DESC, p.part_id
                   ) AS rank
              FROM manifestation_parts p
              LEFT JOIN recycled_res b ON b.res_id = p.part_id
             WHERE p.position IS NOT NULL) ranked
     WHERE ranked.rank > 1
    """
  end
end
