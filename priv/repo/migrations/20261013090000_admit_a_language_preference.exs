defmodule Pluteus.Repo.Migrations.AdmitALanguagePreference do
  use Ecto.Migration

  @keys ~w(
    theme contrast motion density text_size described_audio automatic_preview
    next_member_offer
    language
    caption_face caption_size caption_ground caption_edge
    browse_continue browse_recently_added browse_people browse_places browse_time
    browse_sets browse_everything
  )

  @without_language List.delete(@keys, "language")

  def up do
    replace_key_check(@keys)
  end

  def down do
    execute("DELETE FROM principal_preferences WHERE key = 'language'")

    replace_key_check(@without_language)
  end

  defp replace_key_check(keys) do
    drop(constraint(:principal_preferences, :preference_key_is_known))

    create(
      constraint(:principal_preferences, :preference_key_is_known,
        check: "key = ANY (ARRAY[#{quoted(keys)}]::text[])"
      )
    )
  end

  defp quoted(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
