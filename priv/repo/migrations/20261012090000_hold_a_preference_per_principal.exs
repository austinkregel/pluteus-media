defmodule Pluteus.Repo.Migrations.HoldAPreferencePerPrincipal do
  use Ecto.Migration

  # One row per preference key.
  #
  # The database checks the key against this list (`preference_key_is_known`). A test
  # asserts that this list agrees with the registry. The value's domain is held by the
  # registry, since it differs per key.
  @keys ~w(
    theme contrast motion density text_size described_audio automatic_preview
    next_member_offer
    caption_face caption_size caption_ground caption_edge
    browse_continue browse_recently_added browse_people browse_places browse_time
    browse_sets browse_everything
  )

  def up do
    create table(:principal_preferences, primary_key: false) do
      add :principal_id, references(:principals, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :key, :text, primary_key: true
      add :value, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:principal_preferences, :preference_key_is_known,
             check: "key = ANY (ARRAY[#{quoted(@keys)}]::text[])"
           )

    # [spec-10] §14.5: presentation preferences "MUST NOT be visible to another", and §21:
    # they "are not household-visible". Deleting the principal deletes them.
    #
    # No change-feed trigger: preferences are not consumption data (§14.5) and not catalog
    # writes.
  end

  def down do
    drop table(:principal_preferences)
  end

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
