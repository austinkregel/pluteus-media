defmodule Pluteus.Repo.Migrations.SignAnAppInWithAnAppPassword do
  use Ecto.Migration

  # spec-07 §3.2. An app password is held as a digest and sealed, so a credential holds
  # both or neither, and a revoked one holds neither.
  #
  # A key held only as a digest cannot be sealed, since the key itself is nowhere. Its
  # credential keeps its device and what was recorded on it, and holds no password.
  def up do
    alter table(:principals) do
      add :username, :text
    end

    # Each principal is named by what precedes the `@` of the identity it first arrived
    # under, numbered where two would be alike.
    execute """
    WITH first_identity AS (
      SELECT DISTINCT ON (principal_id) principal_id, subject
      FROM principal_identities
      ORDER BY principal_id, inserted_at, id
    ), stated AS (
      SELECT principal_id,
             left(coalesce(nullif(regexp_replace(split_part(subject, '@', 1), '\\s', '', 'g'), ''),
                           'member'), 60) AS name
      FROM first_identity
    ), numbered AS (
      SELECT principal_id, name,
             row_number() OVER (PARTITION BY lower(name) ORDER BY principal_id) AS place
      FROM stated
    )
    UPDATE principals
    SET username = CASE WHEN place = 1 THEN name ELSE name || place END
    FROM numbered
    WHERE numbered.principal_id = principals.id
    """

    create unique_index(:principals, ["lower(username)"], name: :principals_username_index)

    create constraint(:principals, :username_is_one_word, check: "username ~ '^[^[:space:]]+$'")

    rename table(:device_credentials), :key_digest, to: :password_digest

    execute "ALTER INDEX device_credentials_key_digest_index " <>
              "RENAME TO device_credentials_password_digest_index"

    alter table(:device_credentials) do
      add :password_sealed, :binary
    end

    execute "UPDATE device_credentials SET password_digest = NULL " <>
              "WHERE password_digest IS NOT NULL"

    create constraint(:device_credentials, :app_password_is_whole,
             check: "(password_digest IS NULL) = (password_sealed IS NULL)"
           )

    create constraint(:device_credentials, :revoked_credential_holds_no_password,
             check: "revoked_at IS NULL OR password_sealed IS NULL"
           )
  end

  def down do
    drop constraint(:device_credentials, :revoked_credential_holds_no_password)
    drop constraint(:device_credentials, :app_password_is_whole)

    alter table(:device_credentials) do
      remove :password_sealed
    end

    execute "ALTER INDEX device_credentials_password_digest_index " <>
              "RENAME TO device_credentials_key_digest_index"

    rename table(:device_credentials), :password_digest, to: :key_digest

    drop constraint(:principals, :username_is_one_word)
    drop index(:principals, ["lower(username)"], name: :principals_username_index)

    alter table(:principals) do
      remove :username
    end
  end
end
