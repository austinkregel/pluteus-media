defmodule Pluteus.Repo.Migrations.ReadAContainersOwnDocument do
  use Ecto.Migration

  def change do
    alter table(:acquisitions) do
      add :container_tags, :map, null: false, default: "{}"
    end
  end
end
