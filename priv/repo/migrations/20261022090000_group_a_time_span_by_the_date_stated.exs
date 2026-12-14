defmodule Pluteus.Repo.Migrations.GroupATimeSpanByTheDateStated do
  use Ecto.Migration

  def up do
    # spec-01 §6.3 refines LRM-R35 into the time a manifestation was issued. A time-span has
    # no subtype table: it is a res row and the name it is known by.
    #
    # The key is the date as the container stated it: `2019` and `2019-05` are different
    # dates stated to different precisions, so they are different spans.
    #
    # Recorded by ingest outside the catalog. The key is unique, so two placements stating
    # one date serialize on it and join one span. The reference is to res, which survives a
    # purge as a tombstone.
    create table(:time_span_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :time_span_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end
  end

  def down do
    drop table(:time_span_keys)
  end
end
