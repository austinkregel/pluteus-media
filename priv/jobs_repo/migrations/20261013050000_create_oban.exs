defmodule Pluteus.Jobs.Repo.Migrations.CreateOban do
  use Ecto.Migration

  def up, do: Oban.Migrations.up(version: 14)

  def down, do: Oban.Migrations.down(version: 1)
end
