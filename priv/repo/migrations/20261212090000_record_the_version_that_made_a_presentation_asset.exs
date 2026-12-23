defmodule Pluteus.Repo.Migrations.RecordTheVersionThatMadeAPresentationAsset do
  use Ecto.Migration

  @families [
    {"image-160", "image"},
    {"image-320", "image"},
    {"image-640", "image"},
    {"image-1280", "image"},
    {"image-2048", "image"},
    {"image-blur-16", "image"},
    {"image-tiled", "pyramid"},
    {"trickplay-320", "trickplay"},
    {"keyframe", "key_frame"},
    {"waveform-overview-1000", "waveform"},
    {"waveform-detail-10", "waveform"},
    {"waveform-detail-100", "waveform"},
    {"text-extracted", "text"},
    {"text-word-positions", "text"},
    {"text-position-list", "text"}
  ]

  def up do
    alter table(:presentation_assets) do
      add :tool_version_id, references(:tool_versions, type: :uuid, on_delete: :restrict)
    end

    create index(:presentation_assets, [:tool_version_id])

    tools =
      @families
      |> Enum.map(fn {_profile, family} -> family end)
      |> Enum.uniq()
      |> Enum.map_join(", ", fn family ->
        "('#{UUIDv7.generate()}'::uuid, 'pluteus-presentation-#{family}', '1', now(), now())"
      end)

    execute("""
    INSERT INTO tool_versions (id, tool, version, inserted_at, updated_at)
    VALUES #{tools}
    ON CONFLICT (tool, version) DO NOTHING
    """)

    execute("""
    UPDATE presentation_assets AS p
    SET tool_version_id = t.id
    FROM (VALUES #{values()}) AS families(profile, family)
    JOIN tool_versions AS t
      ON t.tool = 'pluteus-presentation-' || families.family AND t.version = '1'
    WHERE p.profile = families.profile
    """)

    execute("ALTER TABLE presentation_assets ALTER COLUMN tool_version_id SET NOT NULL")
  end

  def down do
    alter table(:presentation_assets) do
      remove :tool_version_id
    end
  end

  defp values,
    do: Enum.map_join(@families, ", ", fn {profile, family} -> "('#{profile}', '#{family}')" end)
end
