defmodule Pluteus.Repo.Migrations.CreatePlacement do
  use Ecto.Migration

  @provenances ~w(seeded automatic local)

  def up do
    create table(:categories, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :res_id, references(:res, type: :uuid, on_delete: :nothing), null: false
      add :scheme, :string, null: false
      add :value, :string, null: false
      add :provenance, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:categories, [:res_id, :scheme, :provenance])

    create constraint(:categories, :category_provenance_must_be_known,
             check: "provenance IN (#{Enum.map_join(@provenances, ", ", &"'#{&1}'")})"
           )

    execute """
    CREATE TRIGGER record_catalog_write
      AFTER INSERT OR UPDATE OR DELETE ON categories
      FOR EACH ROW EXECUTE FUNCTION record_catalog_write('res_id', 'scheme', 'provenance');
    """

    create table(:release_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :release_manifestation_id, references(:res, type: :uuid, on_delete: :nothing)
      add :release_expression_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:release_keys, :a_release_key_names_both_or_neither,
             check: "num_nulls(release_manifestation_id, release_expression_id) IN (0, 2)"
           )

    create table(:analysis_sources, primary_key: false) do
      add :manifestation_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :digital_item_id, references(:res, type: :uuid, on_delete: :nothing), null: false
      add :named_by, references(:principals, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end

    repoint(:acquisitions, :digital_item_id, :res)
    repoint(:ingest_findings, :digital_item_id, :res)
  end

  def down do
    repoint(:ingest_findings, :digital_item_id, :digital_items)
    repoint(:acquisitions, :digital_item_id, :digital_items)

    drop table(:analysis_sources)
    drop table(:release_keys)

    execute "DROP TRIGGER record_catalog_write ON categories"
    drop table(:categories)
  end

  defp repoint(table, column, to) do
    execute "ALTER TABLE #{table} DROP CONSTRAINT #{table}_#{column}_fkey"

    execute """
    ALTER TABLE #{table} ADD CONSTRAINT #{table}_#{column}_fkey
      FOREIGN KEY (#{column}) REFERENCES #{to}(id)
    """
  end
end
