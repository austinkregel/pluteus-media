defmodule Pluteus.Repo.Migrations.SayWhoSaidAnAttribute do
  use Ecto.Migration

  def change do
    alter table(:expressions) do
      add :attributes_said, :map, null: false, default: %{}
    end

    alter table(:works) do
      add :attributes_said, :map, null: false, default: %{}
    end
  end
end
