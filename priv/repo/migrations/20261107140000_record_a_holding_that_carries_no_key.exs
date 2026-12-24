defmodule Pluteus.Repo.Migrations.RecordAHoldingThatCarriesNoKey do
  use Ecto.Migration

  def up do
    drop constraint(:match_records, :a_resolved_match_holds_its_answer)

    create constraint(:match_records, :a_resolved_match_holds_its_answer,
             check:
               "state IN ('keyed', 'failed') " <>
                 "OR (state = 'empty' AND query = '{}'::jsonb AND response IS NULL) " <>
                 "OR (response IS NOT NULL AND basis IS NOT NULL)"
           )
  end

  def down do
    drop constraint(:match_records, :a_resolved_match_holds_its_answer)

    create constraint(:match_records, :a_resolved_match_holds_its_answer,
             check: "state IN ('keyed', 'failed') OR (response IS NOT NULL AND basis IS NOT NULL)"
           )
  end
end
