defmodule Pluteus.Corpus.Repo.Migrations.HoldTheOpenLibraryEditions do
  use Ecto.Migration

  def up do
    execute "CREATE SCHEMA open_library"

    execute """
    CREATE TABLE open_library.edition_isbn (
      isbn text NOT NULL,
      edition text NOT NULL
    )
    """

    execute """
    CREATE TABLE open_library.edition_work (
      edition text NOT NULL,
      work text NOT NULL
    )
    """

    execute """
    CREATE TABLE open_library.redirect (
      key text NOT NULL,
      location text NOT NULL
    )
    """
  end

  def down do
    execute "DROP SCHEMA open_library CASCADE"
  end
end
