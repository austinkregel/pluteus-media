defmodule Pluteus.Repo.Migrations.RecordWhatHappenedToTheHoldings do
  use Ecto.Migration

  # spec-01 §11.2's platform class: what happened to the holdings, visible to the
  # household.
  #
  # `recorded_by` is the principal who acted. The household sees what was corrected and
  # by whom (spec-06 §6.4).
  def change do
    create table(:platform_events, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :type, :string, null: false

      add :res_id, references(:res, type: :uuid, column: :id, on_delete: :nothing), null: false

      add :recorded_by, references(:principals, type: :uuid, on_delete: :nothing), null: false
      add :occurred_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:platform_events, [:occurred_at])
    create index(:platform_events, [:res_id])
  end
end
