defmodule Pluteus.Repo.Migrations.LetALibraryFileWaitForItsDigest do
  use Ecto.Migration

  def up do
    alter table(:acquisitions) do
      add :sample, :text
    end

    drop constraint(:acquisitions, :measured_once_stored)

    create constraint(:acquisitions, :measured_once_stored,
             check:
               "state IN ('recorded', 'vanished') OR (size IS NOT NULL " <>
                 "AND (digest IS NULL) = (digest_algorithm IS NULL) " <>
                 "AND (digest IS NOT NULL OR (root IS NOT NULL AND sample IS NOT NULL)))"
           )

    alter table(:assets) do
      modify :digest, :text, null: true
      modify :digest_algorithm, :string, null: true
    end

    create constraint(:assets, :digest_names_its_algorithm,
             check: "(digest IS NULL) = (digest_algorithm IS NULL)"
           )

    create constraint(:assets, :only_a_library_file_waits_for_its_digest,
             check: "digest IS NOT NULL OR location LIKE 'library:%'"
           )

    alter table(:presentation_assets) do
      modify :source_digest, :text, null: true
    end
  end

  def down do
    alter table(:presentation_assets) do
      modify :source_digest, :text, null: false
    end

    drop constraint(:assets, :only_a_library_file_waits_for_its_digest)
    drop constraint(:assets, :digest_names_its_algorithm)

    alter table(:assets) do
      modify :digest, :text, null: false
      modify :digest_algorithm, :string, null: false
    end

    drop constraint(:acquisitions, :measured_once_stored)

    create constraint(:acquisitions, :measured_once_stored,
             check:
               "state IN ('recorded', 'vanished') OR num_nulls(size, digest, digest_algorithm) = 0"
           )

    alter table(:acquisitions) do
      remove :sample
    end
  end
end
