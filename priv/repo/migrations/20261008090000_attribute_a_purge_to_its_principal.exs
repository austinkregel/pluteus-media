defmodule Pluteus.Repo.Migrations.AttributeAPurgeToItsPrincipal do
  use Ecto.Migration

  def change do
    alter table(:tombstones) do
      add :purged_by, references(:principals, type: :uuid, on_delete: :nothing), null: false
    end
  end
end
