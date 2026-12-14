defmodule Pluteus.Repo.Migrations.HoldAChosenExpressionPerPrincipal do
  use Ecto.Migration

  # [spec-10] §8.1: where a work's significant attributes do not separate its expressions,
  # the surface asks once and records the answer. One row per principal per work; a second
  # answer replaces the first.
  #
  # The preference store's key check lists every key, so a per-work choice is held in this
  # table.
  #
  # The principal reference cascades on delete. No change-feed trigger: a choice is not a
  # catalog write, and is not consumption data (§14.5).
  #
  # `expression_id` is a plain reference, not a composite one with `work_id`. spec-03 §8.3's
  # same-work decision reparents an expression. That the expression realizes the work is
  # checked where the choice is recorded.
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
