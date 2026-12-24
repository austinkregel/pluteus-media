defmodule Pluteus.Repo.Migrations.RecordWhatADecisionMoved do
  use Ecto.Migration

  @levels ~w(same_holding same_manifestation same_expression same_work)

  def up do
    alter table(:duplicate_candidates) do
      add :moved, :map
    end

    execute """
    UPDATE duplicate_candidates c
       SET moved = f.detail -> 'moved'
      FROM ingest_findings f
     WHERE f.kind = 'equated'
       AND (f.detail ->> 'candidate')::uuid = c.id
       AND c.decision IN (#{quoted(@levels)})
    """

    execute "UPDATE ingest_findings SET detail = detail - 'moved' WHERE kind = 'equated'"

    create constraint(:duplicate_candidates, :a_decision_records_what_it_moved,
             check:
               "(decision IS NOT NULL AND decision IN (#{quoted(@levels)})) = (moved IS NOT NULL)"
           )

    drop constraint(:duplicate_candidates, :a_proposal_is_decided_as_proposed)

    create constraint(:duplicate_candidates, :a_proposal_is_decided_as_proposed,
             check:
               "decision IS NULL " <>
                 "OR decision = 'distinct' " <>
                 "OR (proposed IS NULL AND decision <> 'place_of_capture') " <>
                 "OR (proposed = 'place_of_capture' AND decision = 'place_of_capture') " <>
                 "OR (proposed <> 'place_of_capture' AND decision IN (#{quoted(@levels)}))"
           )
  end

  def down do
    drop constraint(:duplicate_candidates, :a_proposal_is_decided_as_proposed)

    create constraint(:duplicate_candidates, :a_proposal_is_decided_as_proposed,
             check:
               "decision IS NULL " <>
                 "OR decision = 'distinct' " <>
                 "OR (proposed IS NULL AND decision <> 'place_of_capture') " <>
                 "OR (proposed IS NOT NULL AND decision = proposed)"
           )

    drop constraint(:duplicate_candidates, :a_decision_records_what_it_moved)

    execute """
    UPDATE ingest_findings f
       SET detail = jsonb_set(f.detail, '{moved}', c.moved)
      FROM duplicate_candidates c
     WHERE f.kind = 'equated'
       AND (f.detail ->> 'candidate')::uuid = c.id
       AND c.moved IS NOT NULL
    """

    alter table(:duplicate_candidates) do
      remove :moved
    end
  end

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
