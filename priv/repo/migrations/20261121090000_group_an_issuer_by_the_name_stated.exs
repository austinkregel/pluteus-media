defmodule Pluteus.Repo.Migrations.GroupAnIssuerByTheNameStated do
  use Ecto.Migration

  def up do
    create table(:issuer_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :issuer_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end
  end

  def down do
    drop table(:issuer_keys)
  end
end
