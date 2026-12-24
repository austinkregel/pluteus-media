defmodule Pluteus.Repo.Migrations.HoldTheRegistrationWithTheProvider do
  use Ecto.Migration

  def change do
    create table(:oidc_registrations, primary_key: false) do
      add :issuer, :text, primary_key: true
      add :client_id, :text, null: false
      add :client_secret_sealed, :binary, null: false
      add :access_token_sealed, :binary, null: false
      add :client_uri, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end
  end
end
