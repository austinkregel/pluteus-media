defmodule Pluteus.Repo.Migrations.MintTheSystemPrincipal do
  use Ecto.Migration

  def up do
    execute """
    INSERT INTO principals (id, role, inserted_at, updated_at)
    VALUES ('#{UUIDv7.generate()}', 'system', now() AT TIME ZONE 'utc', now() AT TIME ZONE 'utc')
    ON CONFLICT (role) WHERE role = 'system' DO NOTHING
    """
  end

  def down, do: :ok
end
