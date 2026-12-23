defmodule Pluteus.Repo.Migrations.HoldAReadingInSeveralParts do
  use Ecto.Migration

  def up do
    create table(:narration_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :narration_manifestation_id, references(:res, type: :uuid, on_delete: :nothing)
      add :narration_digital_item_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:narration_keys, :a_narration_key_names_both_or_neither,
             check: "num_nulls(narration_manifestation_id, narration_digital_item_id) IN (0, 2)"
           )
  end

  def down do
    drop table(:narration_keys)
  end
end
