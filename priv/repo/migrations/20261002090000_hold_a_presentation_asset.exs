defmodule Pluteus.Repo.Migrations.HoldAPresentationAsset do
  use Ecto.Migration

  def change do
    create table(:presentation_assets, primary_key: false) do
      add :subject_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :profile, :string, primary_key: true

      add :ordinal, :integer, primary_key: true, default: 0

      add :location, :text, null: false
      add :media_type, :text, null: false
      add :size, :bigint, null: false
      add :digest, :text, null: false
      add :digest_algorithm, :string, null: false

      add :width, :integer
      add :height, :integer

      add :descriptor, :map, null: false, default: %{}

      add :source_asset_id, references(:assets, type: :uuid, on_delete: :nothing), null: false
      add :source_digest, :text, null: false

      add :generated_at, :utc_datetime_usec, null: false

      add :last_served_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:presentation_assets, [:location])
    create index(:presentation_assets, [:subject_id])
    create index(:presentation_assets, [:source_asset_id])

    create index(:presentation_assets, [:last_served_at])

    create constraint(:presentation_assets, :size_is_not_negative, check: "size >= 0")

    create constraint(:presentation_assets, :ordinal_is_not_negative, check: "ordinal >= 0")

    create constraint(:presentation_assets, :geometry_is_whole,
             check: "num_nulls(width, height) IN (0, 2)"
           )

    create constraint(:presentation_assets, :dimensions_are_positive,
             check: "(width IS NULL OR width > 0) AND (height IS NULL OR height > 0)"
           )

    create table(:presentation_evictions, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :started_at, :utc_datetime_usec, null: false
      add :finished_at, :utc_datetime_usec
      add :considered, :integer
      add :evicted, :integer
      add :bytes_reclaimed, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create index(:presentation_evictions, [:started_at])

    create constraint(:presentation_evictions, :a_finished_run_states_what_it_did,
             check: "finished_at IS NULL OR num_nulls(considered, evicted, bytes_reclaimed) = 0"
           )
  end
end
