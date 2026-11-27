defmodule Pluteus.Repo.Migrations.KeepWhatWasChangedTogether do
  use Ecto.Migration

  # [spec-10] §15.2's field tier applied to several at once from a browse surface: a maker
  # named or a date set on a selection. Each is kept with what it said, what every field it
  # wrote said before and after, and the address of the surface it was made from, so it can
  # be undone from that surface for as long as nothing has changed those fields since.
  #
  # The catalog writes it made are attributed and fed as every catalog write is. This row
  # is not one, so it carries no change-feed trigger.
  def change do
    create table(:bulk_changes, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :made_by, references(:principals, type: :uuid), null: false
      add :address, :text, null: false
      add :said, :map, null: false
      add :fields, {:array, :map}, null: false
      add :undone_by, references(:principals, type: :uuid)
      add :undone_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:bulk_changes, :an_undoing_is_attributed,
             check: "(undone_by IS NULL) = (undone_at IS NULL)"
           )

    create constraint(:bulk_changes, :a_change_wrote_something, check: "cardinality(fields) > 0")

    create index(:bulk_changes, [:address, :inserted_at])
  end
end
