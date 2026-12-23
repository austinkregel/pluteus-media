defmodule Pluteus.Repo.Migrations.NumberDevicesForPlayers do
  use Ecto.Migration

  def change do
    alter table(:devices) do
      add :player_number, :bigserial, null: false
    end

    create unique_index(:devices, [:player_number])
  end
end
