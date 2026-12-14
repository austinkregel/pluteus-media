defmodule Pluteus.Repo.Migrations.AddNomenDerivation do
  use Ecto.Migration

  # LRM-R17, listed among §6.1's required cardinalities. A transliteration, an
  # abbreviation, a shortened form: one nomen built from another.
  #
  # M to 1: a nomen derives from at most one other, held as a scalar column.
  #
  # LRM requires both nomens to be appellations of the same res. A composite foreign key
  # on (derived_from_id, res_id) enforces this, so the database rejects a derivation
  # across two different res.

  def change do
    create unique_index(:nomens, [:id, :res_id], name: :nomens_id_res_id_index)

    alter table(:nomens) do
      add :derived_from_id,
          references(:nomens,
            type: :uuid,
            column: :id,
            with: [res_id: :res_id],
            on_delete: :nilify_all
          )
    end

    create index(:nomens, [:derived_from_id])
  end
end
