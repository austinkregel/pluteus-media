defmodule Pluteus.Repo.Migrations.GroupATimeSpanByTheDateStated do
  use Ecto.Migration

  def up do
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
