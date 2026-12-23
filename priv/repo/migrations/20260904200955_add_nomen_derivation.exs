defmodule Pluteus.Repo.Migrations.AddNomenDerivation do
  use Ecto.Migration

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
