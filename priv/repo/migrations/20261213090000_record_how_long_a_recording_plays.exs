defmodule Pluteus.Repo.Migrations.RecordHowLongARecordingPlays do
  use Ecto.Migration

  # spec-04 §5.4: how long a recording's sound plays once decoded, beside what its file
  # states. Null is a recording nobody has played through yet, which is what makes it due.
  @stages ~w(acquire examine identify place normalize analyse purge credit corpus match)

  def up do
    alter table(:acquisitions) do
      add :decoded_ms, :bigint
    end

    create constraint(:acquisitions, :decoded_length_is_not_negative, check: "decoded_ms >= 0")

    create constraint(:acquisitions, :only_a_recording_is_played_through,
             check: "decoded_ms IS NULL OR media_class = 'audio'"
           )

    replace_stages(@stages ++ ["play"])
  end

  def down do
    execute "DELETE FROM ingest_findings WHERE stage = 'play'"
    replace_stages(@stages)

    alter table(:acquisitions) do
      remove :decoded_ms
    end
  end

  defp replace_stages(stages) do
    drop constraint(:ingest_findings, :stage_must_be_known)

    create constraint(:ingest_findings, :stage_must_be_known,
             check: "stage IN (#{Enum.map_join(stages, ", ", &"'#{&1}'")})"
           )
  end
end
