defmodule Pluteus.Repo.Migrations.TakeTheQueueOutOfTheCatalogue do
  use Ecto.Migration

  def up, do: Oban.Migrations.down(version: 1)

  def down, do: Oban.Migrations.up(version: 14)
end
