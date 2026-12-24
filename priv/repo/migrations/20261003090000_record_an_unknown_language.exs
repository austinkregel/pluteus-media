defmodule Pluteus.Repo.Migrations.RecordAnUnknownLanguage do
  use Ecto.Migration

  def change do
    alter table(:nomens) do
      add :language_unknown, :boolean, null: false, default: false
    end

    create constraint(:nomens, :an_unknown_language_is_not_also_stated,
             check: "language IS NULL OR NOT language_unknown"
           )
  end
end
