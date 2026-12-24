defmodule Pluteus.Repo.Migrations.FindANameByAnyPartOfIt do
  use Ecto.Migration

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm"

    execute """
    CREATE INDEX nomens_nomen_string_trigrams ON nomens
    USING gin (nomen_string gin_trgm_ops)
    """
  end

  def down do
    execute "DROP INDEX nomens_nomen_string_trigrams"
    execute "DROP EXTENSION pg_trgm"
  end
end
