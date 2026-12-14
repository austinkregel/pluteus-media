defmodule Pluteus.Repo.Migrations.RaiseOneCandidatePerPair do
  use Ecto.Migration

  # spec-03 §8.3 and [spec-05] §8.5. A pair has one candidate row. `signal` is the signal
  # that first raised it.
  #
  # The database enforces one row per pair.
  def up do
    # Where a pair holds several rows, the decided one is kept, then the earliest
    # detected. `down` cannot restore the removed rows, and where one pair holds two
    # different decisions one of them is lost.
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
