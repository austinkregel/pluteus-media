defmodule Pluteus.Repo.Migrations.AnnounceAFileArriving do
  use Ecto.Migration

  def change do
    alter table(:platform_events) do
      modify :res_id, :uuid, null: true, from: {:uuid, null: false}

      add :acquisition_id, references(:acquisitions, type: :uuid, on_delete: :nothing)
    end

    create index(:platform_events, [:acquisition_id])

    create constraint(:platform_events, :one_subject,
             check: "num_nonnulls(res_id, acquisition_id) = 1"
           )
  end
end
