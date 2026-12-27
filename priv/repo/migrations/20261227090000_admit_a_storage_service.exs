defmodule Pluteus.Repo.Migrations.AdmitAStorageService do
  use Ecto.Migration

  def change do
    create table(:storage_services, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :key_digest, :text, null: false
      add :code, :text, null: false
      add :name, :text, null: false
      add :version, :text, null: false
      add :roots, {:array, :text}, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :approved_at, :utc_datetime_usec
      add :approved_by, references(:principals, type: :uuid, on_delete: :nothing)
      add :revoked_at, :utc_datetime_usec
      add :revoked_by, references(:principals, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:storage_services, [:key_digest])

    create constraint(:storage_services, :approval_is_attributed,
             check: "(approved_at IS NULL) = (approved_by IS NULL)"
           )

    create constraint(:storage_services, :revocation_is_attributed,
             check: "(revoked_at IS NULL) = (revoked_by IS NULL)"
           )

    create table(:storage_readings, primary_key: false) do
      add :asset_id, references(:assets, type: :uuid, on_delete: :delete_all), primary_key: true
      add :asked_at, :utc_datetime_usec
      add :service_id, references(:storage_services, type: :uuid, on_delete: :nothing)
      add :lease, :uuid
      add :leased_until, :utc_datetime_usec
      add :outcome, :text
      add :error, :text
      add :finished_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:storage_readings, [:lease])
    create index(:storage_readings, [:service_id])

    create constraint(:storage_readings, :a_lease_has_a_holder_and_an_end,
             check:
               "(lease IS NULL) = (leased_until IS NULL) " <>
                 "AND (lease IS NULL OR service_id IS NOT NULL)"
           )

    create constraint(:storage_readings, :an_outcome_has_a_moment,
             check: "(outcome IS NULL) = (finished_at IS NULL)"
           )

    create index(:acquisitions, [:size])
  end
end
