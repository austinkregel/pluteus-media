defmodule Pluteus.Repo.Migrations.NameTheLevelAMusicbrainzIdentifierIdentifies do
  use Ecto.Migration

  def up, do: move_scheme("musicbrainz", "musicbrainz_artist")

  def down, do: move_scheme("musicbrainz_artist", "musicbrainz")

  defp move_scheme(from, to) do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM nomens WHERE scheme = '#{from}') THEN
        PERFORM set_config(
          'pluteus.actor',
          (SELECT id::text FROM principals WHERE role = 'system'),
          true
        );

        UPDATE nomens SET scheme = '#{to}' WHERE scheme = '#{from}';
      END IF;
    END $$;
    """
  end
end
