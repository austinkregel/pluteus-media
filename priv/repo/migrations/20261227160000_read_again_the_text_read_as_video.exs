defmodule Pluteus.Repo.Migrations.ReadAgainTheTextReadAsVideo do
  use Ecto.Migration

  def up do
    execute """
    UPDATE acquisitions
       SET format = NULL,
           updated_at = now() AT TIME ZONE 'utc'
     WHERE state = 'stored'
       AND probe->'format'->>'format_name' = 'tty'
    """
  end

  def down, do: :ok
end
