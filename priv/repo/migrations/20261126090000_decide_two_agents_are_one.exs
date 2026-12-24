defmodule Pluteus.Repo.Migrations.DecideTwoAgentsAreOne do
  use Ecto.Migration

  @signals ~w(digest perceptual external_identifier member matching)
  @decisions ~w(same_holding same_manifestation same_expression same_work distinct place_of_capture)
  @levels ~w(same_holding same_manifestation same_expression same_work)

  def up do
    replace(:signal_must_be_known, "signal", @signals ++ ["shared_name"])
    replace(:decision_must_be_known, "decision", @decisions ++ ["same_agent"], nullable: true)

    drop constraint(:duplicate_candidates, :a_decision_records_what_it_moved)

    create constraint(:duplicate_candidates, :a_decision_records_what_it_moved,
             check: moved(@levels ++ ["same_agent"])
           )
  end

  def down do
    drop constraint(:duplicate_candidates, :a_decision_records_what_it_moved)

    create constraint(:duplicate_candidates, :a_decision_records_what_it_moved,
             check: moved(@levels)
           )

    replace(:decision_must_be_known, "decision", @decisions, nullable: true)
    replace(:signal_must_be_known, "signal", @signals)
  end

  defp moved(levels),
    do: "(decision IS NOT NULL AND decision IN (#{quoted(levels)})) = (moved IS NOT NULL)"

  defp replace(name, column, values, options \\ []) do
    drop constraint(:duplicate_candidates, name)

    known = "#{column} IN (#{quoted(values)})"
    check = if options[:nullable], do: "#{column} IS NULL OR #{known}", else: known

    create constraint(:duplicate_candidates, name, check: check)
  end

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
