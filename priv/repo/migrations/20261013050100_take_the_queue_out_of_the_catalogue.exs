defmodule Pluteus.Repo.Migrations.TakeTheQueueOutOfTheCatalogue do
  use Ecto.Migration

  # Removes the queue tables from this database.
  #
  # Dropping these loses any queued work. spec-04 §3 makes every stage find its own due
  # items from recorded state (criterion 27).
  def up, do: Oban.Migrations.down(version: 1)

  def down, do: Oban.Migrations.up(version: 14)
end
