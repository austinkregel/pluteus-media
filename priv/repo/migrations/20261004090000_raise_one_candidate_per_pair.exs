defmodule Pluteus.Repo.Migrations.RaiseOneCandidatePerPair do
  use Ecto.Migration

  def up do
    execute """
    DELETE FROM duplicate_candidates WHERE id IN (
      SELECT id FROM (
        SELECT id, row_number() OVER (
          PARTITION BY left_id, right_id
          ORDER BY (decision IS NOT NULL) DESC, detected_at, id
        ) AS standing
        FROM duplicate_candidates
      ) ranked WHERE ranked.standing > 1
    )
    """

    drop unique_index(:duplicate_candidates, [:left_id, :right_id, :signal])
    create unique_index(:duplicate_candidates, [:left_id, :right_id])
  end

  def down do
    drop unique_index(:duplicate_candidates, [:left_id, :right_id])
    create unique_index(:duplicate_candidates, [:left_id, :right_id, :signal])
  end
end
