defmodule Pluteus.Repo.Migrations.RecordAFindingFromMatching do
  use Ecto.Migration

  @stages ~w(acquire examine identify place normalize analyse purge credit corpus)

  def up, do: replace_stages(@stages ++ ["match"])

  def down, do: replace_stages(@stages)

  defp replace_stages(stages) do
    drop constraint(:ingest_findings, :stage_must_be_known)

    create constraint(:ingest_findings, :stage_must_be_known,
             check: "stage IN (#{Enum.map_join(stages, ", ", &"'#{&1}'")})"
           )
  end
end
