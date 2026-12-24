defmodule Pluteus.Repo.Migrations.AssertAnAbsenceIsAuthored do
  use Ecto.Migration

  @assertions ~w(sought_not_found known_unknowable known_absent)

  def up do
    create constraint(:annotations, :an_absence_assertion_is_authored,
             check: "body_type <> 'absence' OR principal_id IS NOT NULL"
           )

    create constraint(:annotations, :an_absence_assertion_names_a_field,
             check: """
             body_type <> 'absence' OR (
               body->>'field' IS NOT NULL
               AND body->>'assertion' IN (#{in_list(@assertions)})
             )
             """
           )
  end

  def down do
    drop constraint(:annotations, :an_absence_assertion_names_a_field)
    drop constraint(:annotations, :an_absence_assertion_is_authored)
  end

  defp in_list(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
