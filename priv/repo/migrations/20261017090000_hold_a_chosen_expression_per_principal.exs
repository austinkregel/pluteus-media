defmodule Pluteus.Repo.Migrations.HoldAChosenExpressionPerPrincipal do
  use Ecto.Migration

  def up do
    create table(:principal_expression_choices, primary_key: false) do
      add :principal_id, references(:principals, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :work_id, references(:works, type: :uuid, on_delete: :delete_all), primary_key: true

      add :expression_id, references(:expressions, type: :uuid, on_delete: :delete_all),
        null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:principal_expression_choices, [:expression_id])
  end

  def down do
    drop table(:principal_expression_choices)
  end
end
