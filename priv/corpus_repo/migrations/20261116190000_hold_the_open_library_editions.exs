defmodule Pluteus.Corpus.Repo.Migrations.HoldTheOpenLibraryEditions do
  use Ecto.Migration

  # spec-05 §9.3: a book is matched by the ISBN it carries, answered from Open Library's
  # editions dump held locally, which reaches the edition and the work. What is held is
  # what that answer needs and nothing else of an edition's record: each ISBN an edition
  # states, in its thirteen-digit form; each work an edition names; and where a merged
  # edition or work now points, from the redirects dump.
  #
  # Keys are held as the publisher's identifiers, `OL…M` and `OL…W`, without the `/books/`
  # and `/works/` paths its records write them under, since the identifier is what a
  # nomen carries.
  #
  # An import loads a staging schema shaped like this one and exchanges the two, so these
  # tables are the snapshot in use and nothing else (§5.7). They are indexed by the
  # importer once their rows are in.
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
