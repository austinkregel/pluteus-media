defmodule Pluteus.Repo.Migrations.FollowWhereAPlayerIs do
  use Ecto.Migration

  def change do
    # What a player last reported of its timeline (spec-07 §6.5). A player that says only
    # what it plays reports no state, and then has no position or rate either.
    alter table(:now_playing) do
      add :state, :text
      add :position_ms, :bigint
      add :playback_rate, :float
      add :listened_ms, :bigint, null: false, default: 0
      add :counted, :boolean, null: false, default: false
    end

    create constraint(:now_playing, :playback_state_must_be_known,
             check: "state IN ('starting', 'playing', 'paused')"
           )

    create constraint(:now_playing, :a_timeline_is_whole,
             check: """
             (state IS NULL AND position_ms IS NULL AND playback_rate IS NULL) OR
             (state IS NOT NULL AND position_ms IS NOT NULL AND playback_rate IS NOT NULL)
             """
           )

    create constraint(:now_playing, :a_timeline_runs_forward,
             check: "position_ms >= 0 AND playback_rate > 0 AND listened_ms >= 0"
           )
  end
end
