defmodule Pluteus.MusicFixtures do
  @moduledoc """
  A small music library, placed and normalized by the real pipeline, and a
  client key to reach it on the OpenSubsonic surface.

  "Kind of Blue" holds two tracks credited to "Miles Davis" as album artist:
  "So What" with a picture embedded and an LRC lyrics companion, and "Freddie
  Freeloader" tagged Jazz. A `cover.png` in the album's directory is its cover
  art. An untagged WAV is a release of its own.
  """

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Profile
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Music
  alias Pluteus.Repo

  @lyrics """
  [ar:Miles Davis]
  [ti:So What]
  [00:01.50]First line
  [00:03.25][00:07.00]Twice sung
  [00:00.50]Count in
  """

  @spec lyrics() :: String.t()
  def lyrics, do: @lyrics

  @doc """
  Places the library and returns its identifiers: `albums` and `songs` by
  title, and the bytes of the cover companion.
  """
  @spec library!() :: map()
  def library! do
    inbox = inbox!()
    cover = media!(:png)

    # Inbox paths key what ingest records of a file, so each library's
    # directories are its own, and concurrent tests do not wait on each other.
    album = "KoB #{System.unique_integer([:positive])}"
    loose = "loose #{System.unique_integer([:positive])}"
    # Release keys are unique too, and one per library keeps them apart. So is
    # the artist's name, which keys the artist every credit here names.
    release = Ecto.UUID.generate()
    artist = "Miles Davis #{System.unique_integer([:positive])}"
    # And the date. Placement holds the row for the date a file states until its
    # transaction ends, so two writers stating one date queue rather than make two spans
    # of it — and a test's transaction lasts the whole test, so every library stating one
    # date would queue behind whichever test placed it first. A day of its own within the
    # year keeps the year every test reads and gives each library a row of its own.
    issued = Date.add(~D[1959-01-01], rem(System.unique_integer([:positive]), 365))

    files = %{
      "#{album}/01 So What.flac" =>
        media!(:flac,
          art: true,
          tags:
            kind_of_blue(release, artist, issued, %{
              "title" => "So What",
              "track" => "1",
              "genre" => "Modal"
            })
        ),
      "#{album}/02 Freddie.flac" =>
        media!(:flac,
          tags:
            kind_of_blue(release, artist, issued, %{
              "title" => "Freddie Freeloader",
              "track" => "2",
              "genre" => "Jazz"
            })
        ),
      "#{album}/cover.png" => cover,
      "#{album}/01 So What.lrc" => @lyrics,
      "#{album}/about.nfo" => "Recorded at Columbia 30th Street Studio.\n",
      # Filed where a household files music, which is what says what it is: a PCM capture
      # carries no tags of its own and nothing else states anything about it (§6.3).
      "music/#{loose}/untitled.wav" => media!(:wav)
    }

    for {path, bytes} <- files, do: drop!(inbox, path, bytes)

    placed =
      inbox
      |> acquire_settled!(~U[2026-09-18 12:00:00.000000Z])
      |> acquired()
      |> Enum.map(&Ingest.get_acquisition!/1)

    place_all!(inbox)
    Normalize.normalize_due()

    songs =
      for acquisition <- placed,
          acquisition = Ingest.get_acquisition!(acquisition.id),
          acquisition.media_class == :audio,
          into: %{} do
        track = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
        {Path.basename(acquisition.inbox_path), track}
      end

    albums = Map.new(songs, fn {name, track} -> {name, album_of(track)} end)

    %{
      release: release,
      songs: songs,
      albums: albums,
      artist: artist,
      artist_id: artist_id(albums["01 So What.flac"]),
      cover: cover
    }
  end

  defp kind_of_blue(release, artist, issued, tags) do
    Map.merge(
      %{
        "musicbrainz_albumid" => release,
        "album" => "Kind of Blue",
        "album_artist" => artist,
        "artist" => artist,
        "date" => Date.to_iso8601(issued)
      },
      tags
    )
  end

  # The artist the album's credits name, which is a res and can be starred.
  defp artist_id(album_id) do
    [%{id: id}] = Music.album(album_id, %Profile{}).artists
    id
  end

  defp album_of(track) do
    Repo.one!(
      from t in ManifestationPart,
        join: m in ManifestationPart,
        on: m.part_id == t.whole_id,
        where: t.part_id == ^track,
        select: m.whole_id
    )
  end
end
