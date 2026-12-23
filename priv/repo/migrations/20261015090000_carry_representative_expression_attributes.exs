defmodule Pluteus.Repo.Migrations.CarryRepresentativeExpressionAttributes do
  use Ecto.Migration

  def up do
    alter table(:works) do
      add :representative_attributes, :map, null: false, default: "{}"
    end

    alter table(:expressions) do
      add :significant_attributes, :map, null: false, default: "{}"
    end
  end

  def down do
    alter table(:works) do
      remove :representative_attributes
    end

    alter table(:expressions) do
      remove :significant_attributes
    end
  end
end
