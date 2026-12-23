defmodule Pluteus.Repo.Migrations.HoldAPreferencePerPrincipal do
  use Ecto.Migration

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
  end

  def down do
    drop table(:principal_preferences)
  end

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
