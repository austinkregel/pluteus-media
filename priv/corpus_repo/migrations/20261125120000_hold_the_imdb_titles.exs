defmodule Pluteus.Corpus.Repo.Migrations.HoldTheImdbTitles do
  use Ecto.Migration

  def up do
    execute "CREATE SCHEMA imdb"

    execute """
    CREATE TABLE imdb.title (
      tconst text NOT NULL,
      title_type text NOT NULL
    )
    """

    execute """
    CREATE TABLE imdb.episode (
      tconst text NOT NULL,
      parent text NOT NULL,
      season integer,
      episode integer
    )
    """
  end

  def down do
    execute "DROP SCHEMA imdb CASCADE"
  end
end
