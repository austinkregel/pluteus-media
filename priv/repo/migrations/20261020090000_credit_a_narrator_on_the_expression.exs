defmodule Pluteus.Repo.Migrations.CreditANarratorOnTheExpression do
  use Ecto.Migration

  @roles ~w(artist album_artist author narrator)

  def up do
    alter table(:credits) do
      add :expression_id, references(:expressions, type: :uuid, on_delete: :nothing)
    end

    execute "ALTER TABLE credits ALTER COLUMN work_id DROP NOT NULL"

    create index(:credits, [:expression_id])

    create constraint(:credits, :a_credit_names_a_work_or_an_expression,
             check: "num_nonnulls(work_id, expression_id) = 1"
           )

    drop constraint(:credits, :credit_role_must_be_known)

    create constraint(:credits, :credit_role_must_be_known, check: in_list("role", @roles))

    execute "DROP TRIGGER record_catalog_write ON credits"

    execute """
    CREATE TRIGGER record_catalog_write
      AFTER INSERT OR UPDATE OR DELETE ON credits
      FOR EACH ROW EXECUTE FUNCTION
        record_catalog_write('{id,work_id}', '{work_id,expression_id,agent_id}');
    """
  end

  def down do
    execute "DROP TRIGGER record_catalog_write ON credits"

    execute """
    CREATE TRIGGER record_catalog_write
      AFTER INSERT OR UPDATE OR DELETE ON credits
      FOR EACH ROW EXECUTE FUNCTION record_catalog_write('{id,work_id}', '{work_id,agent_id}');
    """

    drop constraint(:credits, :credit_role_must_be_known)

    create constraint(:credits, :credit_role_must_be_known,
             check: in_list("role", ~w(artist album_artist))
           )

    drop constraint(:credits, :a_credit_names_a_work_or_an_expression)

    execute "DELETE FROM credits WHERE work_id IS NULL"
    execute "ALTER TABLE credits ALTER COLUMN work_id SET NOT NULL"

    alter table(:credits) do
      remove :expression_id
    end
  end

  defp in_list(column, values), do: "#{column} IN (#{Enum.map_join(values, ", ", &"'#{&1}'")})"
end
