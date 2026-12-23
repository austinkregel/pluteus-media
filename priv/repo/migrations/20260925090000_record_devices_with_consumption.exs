defmodule Pluteus.Repo.Migrations.RecordDevicesWithConsumption do
  use Ecto.Migration

  def up do
    create unique_index(:devices, [:id, :principal_id])

    execute("ALTER TABLE now_playing DROP CONSTRAINT now_playing_pkey")

    alter table(:now_playing) do
      remove :client
      add :device_id, own_device(), null: false
    end

    execute("ALTER TABLE now_playing ADD PRIMARY KEY (principal_id, device_id)")

    alter table(:play_queues) do
      remove :changed_by
      add :changed_by_device_id, own_device(), null: false
    end

    alter table(:events) do
      add :device_id, own_device()
    end
  end

  def down do
    alter table(:events) do
      remove :device_id
    end

    alter table(:play_queues) do
      remove :changed_by_device_id
      add :changed_by, :text, null: false
    end

    execute("ALTER TABLE now_playing DROP CONSTRAINT now_playing_pkey")

    alter table(:now_playing) do
      remove :device_id
      add :client, :text, null: false
    end

    execute("ALTER TABLE now_playing ADD PRIMARY KEY (principal_id, client)")

    drop unique_index(:devices, [:id, :principal_id])
  end

  defp own_device do
    references(:devices,
      type: :uuid,
      with: [principal_id: :principal_id],
      on_delete: :nothing
    )
  end
end
