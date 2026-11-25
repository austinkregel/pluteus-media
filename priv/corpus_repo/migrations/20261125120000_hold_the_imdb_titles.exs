defmodule Pluteus.Corpus.Repo.Migrations.HoldTheImdbTitles do
  use Ecto.Migration

  # spec-05 §9.2: a series and its episodes are matched by the identifier a match file
  # states for the show, answered from IMDb's datasets held locally. What is held is what
  # that answer needs and nothing else of a title: each title's type, which says whether
  # an identifier is a series' or a work's (§4.1); and each episode's series, with the
  # season and episode the publisher numbers it at there, either of which the publisher
  # may leave unstated.
  #
  # An import loads a staging schema shaped like this one and exchanges the two, so these
  # tables are the snapshot in use and nothing else (§5.7). They are indexed by the
  # importer once their rows are in.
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
