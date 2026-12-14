defmodule Pluteus.Repo.Migrations.SupersedeAMatchRecordInOneTransaction do
  use Ecto.Migration

  # spec-05 §6.5: a later answer from the same source supersedes the earlier one; only one
  # record per res, scheme and source is current. The reference is checked at commit, so
  # the earlier record can point at its successor before the successor is written.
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
