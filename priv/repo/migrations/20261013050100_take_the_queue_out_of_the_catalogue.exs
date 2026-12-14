defmodule Pluteus.Repo.Migrations.TakeTheQueueOutOfTheCatalogue do
  use Ecto.Migration

  # The queue now has a database of its own, so its tables leave this one. The migration
  # that created them has already run, so it is left as it is.
  #
  # Dropping these loses whatever was queued, which costs nothing. spec-04 §3 makes every
  # stage scheduled work that finds its own due items from recorded state, and criterion
  # 27 asserts it. The suite empties the queue.
  def up, do: Oban.Migrations.down(version: 1)

  def down, do: Oban.Migrations.up(version: 14)
end
