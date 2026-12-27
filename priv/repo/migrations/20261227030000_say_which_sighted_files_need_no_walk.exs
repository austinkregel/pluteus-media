defmodule Pluteus.Repo.Migrations.SayWhichSightedFilesNeedNoWalk do
  use Ecto.Migration

  def change do
    alter table(:library_sightings) do
      add :ready, :boolean, null: false, default: false
    end
  end
end
