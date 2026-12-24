defmodule Pluteus.Repo.Migrations.CreateNomens do
  use Ecto.Migration

  def change do
    create table(:nomens, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :res_id, references(:res, type: :uuid, on_delete: :nothing), null: false

      add :assigner_id, references(:res, type: :uuid, on_delete: :nothing)

      add :nomen_string, :text, null: false
      add :scheme, :text
      add :language, :text
      add :script, :text
      add :context_of_use, :text
      add :reference_source, :text
      add :intended_audience, :text
      add :script_conversion, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:nomens, [:res_id])
    create index(:nomens, [:assigner_id])

    create index(:nomens, [:scheme, :nomen_string])
  end
end
