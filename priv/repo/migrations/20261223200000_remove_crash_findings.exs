defmodule Pluteus.Repo.Migrations.RemoveCrashFindings do
  use Ecto.Migration

  def up do
    execute "DELETE FROM ingest_findings WHERE kind = 'crashed'"
  end
end
