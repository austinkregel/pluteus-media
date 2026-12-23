defmodule Pluteus.Repo.Migrations.AddNomenProvenance do
  use Ecto.Migration

  @provenances ~w(seeded automatic local)

  def change do
    alter table(:nomens) do
      add :provenance, :string, null: false, default: "local"
    end

    create constraint(:nomens, :provenance_must_be_known,
             check: "provenance IN (#{Enum.map_join(@provenances, ", ", &"'#{&1}'")})"
           )

    create index(:nomens, [:provenance])
  end
end
