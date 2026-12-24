defmodule Pluteus.Corpus.Discography do
  @moduledoc "Answers MusicBrainz identifiers from the household's copy, with no outside query."

  alias Pluteus.Corpus.Repo

  @tables %{
    "musicbrainz_recording" => "recording",
    "musicbrainz_track" => "track",
    "musicbrainz_release" => "release",
    "musicbrainz_release_group" => "release_group",
    "musicbrainz_work" => "work"
  }

  @typedoc "What the corpus holds for an identifier."
  @type held :: %{String.t() => String.t() | nil}

  @doc "The identifier an MBID now is, with its name and any identifier it was merged from."
  @spec identifier(String.t(), Ecto.UUID.t()) :: held() | nil
  def identifier(scheme, gid) do
    table = Map.fetch!(@tables, scheme)

    %{rows: rows} =
      Repo.query!(
        """
        SELECT e.gid::text, e.name, NULL FROM musicbrainz.#{table} e WHERE e.gid = $1
        UNION ALL
        SELECT e.gid::text, e.name, r.gid::text
          FROM musicbrainz.#{table}_gid_redirect r
          JOIN musicbrainz.#{table} e ON e.id = r.new_id
         WHERE r.gid = $1
        """,
        [dump_uuid(gid)]
      )

    case rows do
      [] -> nil
      [[current, name, merged]] -> %{"mbid" => current, "name" => name, "merged_from" => merged}
    end
  end

  @doc "The recordings an ISRC is given to, by MBID and name."
  @spec recordings_with_isrc(String.t()) :: [held()]
  def recordings_with_isrc(isrc) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT DISTINCT r.gid::text, r.name
          FROM musicbrainz.isrc i
          JOIN musicbrainz.recording r ON r.id = i.recording
         WHERE i.isrc = $1
         ORDER BY 1
        """,
        [isrc]
      )

    Enum.map(rows, fn [mbid, name] -> %{"mbid" => mbid, "name" => name} end)
  end

  @doc "Every medium a disc ID is attached to, with its release and tracks."
  @spec media_with_disc(String.t()) :: [map()]
  def media_with_disc(discid) do
    %{rows: media} =
      Repo.query!(
        """
        SELECT DISTINCT m.id, m.gid::text, m.position, r.gid::text, r.name
          FROM musicbrainz.cdtoc c
          JOIN musicbrainz.medium_cdtoc mc ON mc.cdtoc = c.id
          JOIN musicbrainz.medium m ON m.id = mc.medium
          JOIN musicbrainz.release r ON r.id = m.release
         WHERE c.discid = $1
         ORDER BY 2
        """,
        [discid]
      )

    for [id, medium, position, release, name] <- media do
      %{
        "medium" => medium,
        "position" => position,
        "release" => %{"mbid" => release, "name" => name},
        "tracks" => tracks_of(id)
      }
    end
  end

  defp tracks_of(medium_id) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT t.position, t.gid::text, t.name, r.gid::text, r.name
          FROM musicbrainz.track t
          JOIN musicbrainz.recording r ON r.id = t.recording
         WHERE t.medium = $1 AND NOT t.is_data_track
         ORDER BY t.position
        """,
        [medium_id]
      )

    for [position, track, name, recording, recording_name] <- rows do
      %{
        "position" => position,
        "track" => %{"mbid" => track, "name" => name},
        "recording" => %{"mbid" => recording, "name" => recording_name}
      }
    end
  end

  defp dump_uuid(gid), do: gid |> Ecto.UUID.dump!()
end
