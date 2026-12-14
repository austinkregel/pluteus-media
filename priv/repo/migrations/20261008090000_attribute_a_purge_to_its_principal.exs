defmodule Pluteus.Repo.Migrations.AttributeAPurgeToItsPrincipal do
  use Ecto.Migration

  # spec-06 §6.2 requires every catalog write to record the acting principal, and
  # a purge is one ([spec-07] §4.3). A purge writes no feed entry, so the tombstone
  # records the attribution.
  #
  # No default and no backfill: a tombstone written before this records no principal,
  # and none can be derived. Where such rows exist, the column cannot be added.
  def change do
    alter table(:tombstones) do
      add :purged_by, references(:principals, type: :uuid, on_delete: :nothing), null: false
    end
  end
end
