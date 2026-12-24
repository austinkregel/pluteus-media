defmodule Pluteus.Repo.Migrations.AddClientKeys do
  use Ecto.Migration

  def change do
    alter table(:devices) do
      add :key_digest, :text
    end

    create unique_index(:devices, [:key_digest], where: "key_digest IS NOT NULL")
  end
end
