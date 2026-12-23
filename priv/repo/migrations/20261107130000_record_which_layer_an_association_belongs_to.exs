defmodule Pluteus.Repo.Migrations.RecordWhichLayerAnAssociationBelongsTo do
  use Ecto.Migration

  def up do
    alter table(:associations) do
      add :provenance, :text
    end

    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM associations) THEN
        PERFORM set_config(
          'pluteus.actor',
          (SELECT id::text FROM principals WHERE role = 'system'),
          true
        );

        UPDATE associations SET provenance = 'automatic';
      END IF;
    END $$;
    """

    execute "ALTER TABLE associations ALTER COLUMN provenance SET NOT NULL"

    create constraint(:associations, :association_provenance_is_known,
             check: "provenance IN ('seeded', 'automatic', 'local')"
           )
  end

  def down do
    drop constraint(:associations, :association_provenance_is_known)

    alter table(:associations) do
      remove :provenance
    end
  end
end
