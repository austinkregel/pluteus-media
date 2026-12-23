defmodule Pluteus.Repo.Migrations.SupersedeAMatchRecordInOneTransaction do
  use Ecto.Migration

  def up do
    execute """
    ALTER TABLE match_records
      ALTER CONSTRAINT match_records_superseded_by_id_fkey DEFERRABLE INITIALLY DEFERRED
    """
  end

  def down do
    execute """
    ALTER TABLE match_records
      ALTER CONSTRAINT match_records_superseded_by_id_fkey NOT DEFERRABLE
    """
  end
end
