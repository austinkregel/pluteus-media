defmodule Pluteus.Repo.Migrations.HoldAPresentationAsset do
  use Ecto.Migration

  # [spec-10] §11.1. A derived artefact a surface asks for by profile name: a graded
  # image, a poster frame, a trickplay sheet, a waveform, extracted text.
  def change do
    create table(:presentation_assets, primary_key: false) do
      # What the artefact is of. A manifestation for an image or a waveform, and
      # whatever §8.1 resolves for a work's tile.
      add :subject_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      # A name from §20's closed set. The set is seed data (spec-01 §17), so there is no
      # check constraint.
      add :profile, :string, primary_key: true

      # Which of several artefacts one profile yields: a trickplay sheet's index, a
      # page of extracted text. One artefact is ordinal zero.
      add :ordinal, :integer, primary_key: true, default: 0

      add :location, :text, null: false
      add :media_type, :text, null: false
      add :size, :bigint, null: false
      add :digest, :text, null: false
      add :digest_algorithm, :string, null: false

      # The derivative's own geometry, which is what a surface reserves space for.
      # Absent for an artefact that is not an image.
      add :width, :integer
      add :height, :integer

      # What the artefact declares about itself: an image's width, a waveform's
      # point count and points per second, a sheet's interval and tiling. Criterion
      # 30 reads this.
      add :descriptor, :map, null: false, default: %{}

      # The bytes it was made from, and their digest then. A source whose digest has
      # since moved makes this artefact stale.
      add :source_asset_id, references(:assets, type: :uuid, on_delete: :nothing), null: false
      add :source_digest, :text, null: false

      add :generated_at, :utc_datetime_usec, null: false

      # Eviction is least-recently-served first (§11.6).
      add :last_served_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:presentation_assets, [:location])
    create index(:presentation_assets, [:subject_id])
    create index(:presentation_assets, [:source_asset_id])

    # §11.6 bounds eviction by least recently served, which is this order.
    create index(:presentation_assets, [:last_served_at])

    create constraint(:presentation_assets, :size_is_not_negative, check: "size >= 0")

    create constraint(:presentation_assets, :ordinal_is_not_negative, check: "ordinal >= 0")

    # An image states both dimensions or neither.
    create constraint(:presentation_assets, :geometry_is_whole,
             check: "num_nulls(width, height) IN (0, 2)"
           )

    create constraint(:presentation_assets, :dimensions_are_positive,
             check: "(width IS NULL OR width > 0) AND (height IS NULL OR height > 0)"
           )

    # §11.6: a run is a row, inserted when it starts and completed when it ends. A run
    # that crashed leaves `finished_at` null.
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
