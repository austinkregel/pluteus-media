defmodule Pluteus.Music.Release do
  @moduledoc """
  A release as the surface it is played on shows it ([spec-10] §12.1, §8.4's bands).

  Everything here is a recorded fact read back, each only where something recorded it:
  who it is credited to, when it was issued, how long it runs, the cover it is known by,
  what its bytes are held as, how the household's MusicBrainz copy identified it, how
  loud it was measured to be, and whether its bytes are still the bytes recorded.

  The tracks are grouped by the medium they are on and numbered as the medium numbers
  them, not by their place in a queue: a release held from its twelfth track onward
  starts at twelve. Each carries the place it takes in the queue playing the release
  fills, which is what pressing it moves to.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Annotations.Annotation
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Streams
  alias Pluteus.Matching.Music, as: Matching
  alias Pluteus.Music
  alias Pluteus.Music.Album
  alias Pluteus.Music.Song
  alias Pluteus.Playback
  alias Pluteus.Principals.Principal
  alias Pluteus.Reading
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName

  @typedoc "One medium of the release and the tracks on it, in the medium's order."
  @type medium :: %{disc: pos_integer() | nil, songs: [Song.t()]}

  @doc """
  What the release surface shows of one album, under one principal's queue.
  """
  @spec of(Album.t(), Ecto.UUID.t(), Profile.t()) :: map()
  def of(%Album{} = album, principal_id, %Profile{} = profile) do
    originals = originals(album)

    %{
      album: album,
      media: media(album.songs),
      titles: titles(album.songs, profile),
      queued_at: queued_at(album.work_id, principal_id, profile),
      artists: artists(album.artists),
      issued: issued(album),
      dated: dated(album),
      issuers: issuers(album.id, profile),
      files: length(originals),
      carriers: carriers(album.id),
      length_ms: length_ms(album.songs),
      cover: Cover.for_manifestation(album.id, album.work_id),
      held_as: held_as(album),
      tracks: length(album.songs),
      held: held(album),
      refused: refused(album.songs),
      positions_from: positions_from(album),
      identified_by: Matching.release_identified_by(album.id),
      loudness: loudness(album),
      standing: originals |> Enum.map(& &1.id) |> Assets.standing(),
      named_by: named_by(album.songs, profile),
      notes: notes([album.id, album.work_id], profile)
    }
  end

  # Each track by the name it is known by, and by §6.3's composed name where resolution
  # gives nothing displayable (§5.3), never left blank.
  defp titles(songs, profile) do
    unnamed = for %Song{title: nil, id: id} <- songs, do: id
    composed = ComposedName.for_many(Repo.all(from r in Res, where: r.id in ^unnamed), profile)

    Map.new(songs, fn song -> {song.id, song.title || Map.fetch!(composed, song.id)} end)
  end

  # How many of its tracks the household holds the bytes of. A release ripped to one file
  # holds all of them in it.
  defp held(%Album{original: nil, songs: songs}), do: Enum.count(songs, & &1.original)
  defp held(%Album{songs: songs}), do: length(songs)

  # Why each track there is nothing to play of cannot be played, keyed by track: a surface
  # says so in the row rather than offering a press that does nothing (§5.2, §17.3).
  defp refused(songs) do
    for song <- songs,
        {:error, refusal} <- [Playback.for_manifestation(song.id)],
        into: %{},
        do: {song.id, refusal}
  end

  # The year the release was issued, as its songs' pages and its tile say it. spec-04
  # records the date a container states on the manifestation the container carries, which
  # for a release held as a file per track is each track, so the release's own year is the
  # one its tracks state. Tracks that state different years are each said, rather than one
  # chosen for the rest.
  defp issued(%Album{id: id, songs: songs}) do
    case Reading.stated(id) do
      nil ->
        years =
          songs
          |> Enum.map(&Reading.stated(&1.id))
          |> Enum.reject(&is_nil/1)
          |> Enum.map(&Reading.year/1)
          |> Enum.uniq()

        if years != [], do: Enum.join(Enum.sort(years), " and ")

      stated ->
        Reading.year(stated)
    end
  end

  # The date the release is dated by, as stated, which is what correcting it starts from:
  # its own, or the one its tracks all state. Tracks that state different dates are each
  # said, since no one of them is the release's.
  defp dated(%Album{id: id, songs: songs}) do
    case Reading.stated(id) do
      nil ->
        case songs |> Enum.map(&Reading.stated(&1.id)) |> Enum.reject(&is_nil/1) |> Enum.uniq() do
          [] -> nil
          [one] -> {:one, one}
          several -> {:several, Enum.sort(several)}
        end

      stated ->
        {:one, stated}
    end
  end

  # The labels that issued it (LRM-R7), by the names they are known by, a label a member
  # named outranking the one its tags named.
  defp issuers(release_id, profile) do
    agents = Catalog.in_force(release_id, Refinements.name!("issued-by"))
    names = Resolution.resolve_many(agents, profile)

    for agent <- agents, names[agent], do: %{id: agent, name: names[agent].nomen_string}
  end

  # What each medium was issued on, as its tracks stated it, once each.
  defp carriers(release_id) do
    scheme = Registry.carrier_scheme()

    for %{part_id: medium} <- Catalog.parts_of(release_id),
        carrier <- [Catalog.category_of(medium, scheme)],
        carrier,
        uniq: true,
        do: carrier
  end

  # What members wrote about the release, on the release itself or on its work, oldest
  # first, each with who wrote it. spec-02 §10 makes an annotation household-visible, so
  # the author is shown; a principal with no person of its own has no name to show, and a
  # person resolution names nothing displayable is named by §6.3's composed name.
  #
  # An assertion about a field's absence is authored too, but it is the field's state and
  # is said in the field's place (§5.2), not here as something written.
  defp notes(target_ids, profile) do
    authored =
      target_ids
      |> Annotations.authored_on_many()
      |> Enum.reject(&(&1.body_type == Annotation.absence()))

    people =
      Repo.all(
        from p in Principal,
          where: p.id in ^Enum.map(authored, & &1.principal_id),
          select: {p.id, p.person_id}
      )
      |> Map.new()

    persons = people |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.uniq()
    names = Resolution.resolve_many(persons, profile)
    unnamed = Enum.reject(persons, &Map.has_key?(names, &1))
    composed = ComposedName.for_many(Repo.all(from r in Res, where: r.id in ^unnamed), profile)

    for annotation <- authored do
      person = people[annotation.principal_id]

      %{annotation: annotation, by: person && author(names[person], composed[person])}
    end
  end

  defp author(nil, composed) when is_binary(composed), do: composed
  defp author(nomen, _composed), do: nomen.nomen_string

  @doc """
  What a tool measured of one track, with the tool and version that measured it, or nil
  where nothing has.

  Only the measures a person reads as a property of the music: the tempo, the key and
  the loudness. The spectral features and the fingerprint are there for matching, and a
  surface that listed them would be showing the model's working.
  """
  @spec measured(Ecto.UUID.t()) :: map() | nil
  def measured(track_id) do
    case Annotations.current_by_tool([track_id], "measurements")[track_id] do
      nil ->
        nil

      by_tool ->
        figures = %{
          tempo_bpm: Music.measure(by_tool, "tempo_bpm"),
          key:
            key(
              Music.measure(by_tool, "key_pitch_class"),
              Music.measure(by_tool, "key_mode_major")
            ),
          loudness_lufs: Music.measure(by_tool, "loudness_lufs")
        }

        # Every tool whose body supplied one of the figures shown, so each is labelled by
        # what computed it and nothing is credited to a tool whose figures are not here.
        shown = ~w(tempo_bpm key_pitch_class loudness_lufs)

        by =
          for {tool, %{version: version, body: body}} <- Enum.sort(by_tool),
              Enum.any?(shown, &Map.has_key?(body, &1)),
              do: "#{tool} #{version}"

        # Bodies carrying none of the figures a person reads leave nothing to show, and a
        # card of only a tool's name would be a card about nothing.
        if by == [], do: nil, else: Map.put(figures, :by, by)
    end
  end

  # The pitch classes from C, as the analysis numbers them.
  @pitches ~w(C C♯ D E♭ E F F♯ G A♭ A B♭ B)

  defp key(pitch, major) when is_integer(pitch) and major in [0, 1] do
    "#{Enum.at(@pitches, pitch)} #{if major == 1, do: "major", else: "minor"}"
  end

  defp key(nil, nil), do: nil

  defp media(songs) do
    songs
    |> Enum.chunk_by(& &1.disc)
    |> Enum.map(fn [first | _rest] = on_it -> %{disc: first.disc, songs: on_it} end)
  end

  # Where each track sits in the queue playing this release fills, so a press moves the
  # queue to the track pressed rather than to whichever track has that number.
  defp queued_at(work_id, principal_id, profile) do
    {entries, _index} = Playback.queue_for(work_id, principal_id, profile)

    entries |> Enum.with_index() |> Map.new(fn {entry, index} -> {entry.res_id, index} end)
  end

  # Linked at the page of the kind each is, which is why the kinds are read.
  defp artists(artists) do
    kinds =
      Repo.all(from r in Res, where: r.id in ^Enum.map(artists, & &1.id), select: {r.id, r.kind})
      |> Map.new()

    for artist <- artists,
        do: %{id: artist.id, name: artist.name, kind: Map.fetch!(kinds, artist.id)}
  end

  # The whole release's length, which is only a length where every track's is known: a
  # sum over the tracks that were measured would be a figure for a shorter release.
  defp length_ms(songs) do
    lengths = Enum.map(songs, &song_ms/1)

    if lengths != [] and Enum.all?(lengths, &is_integer/1), do: Enum.sum(lengths)
  end

  @doc """
  How long one track runs: its region where it is a region of a file holding the whole
  release, and what its own file's container states otherwise. Nil where neither says.
  """
  @spec song_ms(Song.t()) :: non_neg_integer() | nil
  def song_ms(%Song{extent: {from, to}}), do: to - from
  def song_ms(%Song{extent: nil, probe: probe}), do: Streams.duration_ms(probe)

  # A release ripped to one file is held as that file; one held as a file per track is
  # held as each of them.
  defp originals(%Album{original: nil, songs: songs}),
    do: songs |> Enum.map(& &1.original) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)

  defp originals(%Album{original: original}), do: [original]

  # What the bytes arrived as, once per format in the household's word for it, with the
  # figures that tell two copies apart: the bit depth and sampling rate of a format that
  # keeps every sample, and the bit rate of one that does not. A lossy format's rate
  # differs from file to file, so its files are said as the range they span.
  defp held_as(%Album{original: nil, songs: songs}) do
    songs
    |> Enum.filter(& &1.original)
    |> Enum.map(&{Registry.format_name(&1.original.format), audio_stream(&1.probe), &1.probe})
    |> described()
  end

  defp held_as(%Album{original: original, probe: probe}) do
    described([{Registry.format_name(original.format), audio_stream(probe), probe}])
  end

  @doc """
  What one song's bytes arrived as, in the words the release surface says a release's in
  ("FLAC 16/44.1"), or nil where no file of its own is held — a track that is a region of
  a file holding the whole release is held as that release.
  """
  @spec song_held_as(Song.t()) :: String.t() | nil
  def song_held_as(%Song{original: nil}), do: nil

  def song_held_as(%Song{original: original, probe: probe}) do
    [said] = described([{Registry.format_name(original.format), audio_stream(probe), probe}])
    said
  end

  # Bytes nothing has read yet have no stream to describe. Bytes that were read and carry
  # no audio are not a track of a release, and that raises rather than being described
  # as a format with nothing more to say about it.
  defp audio_stream(nil), do: %{}

  defp audio_stream(probe) do
    Enum.find(Map.get(probe, "streams", []), &(&1["codec_type"] == "audio")) ||
      raise ArgumentError, "a release's bytes were read and carry no audio stream"
  end

  defp described(files) do
    files
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.map(fn {format, held} ->
      sampled =
        for {_format, stream, _probe} <- held,
            bits <- [bits(stream)],
            is_integer(bits) and is_binary(stream["sample_rate"]),
            uniq: true,
            do: "#{bits}/#{kilohertz(stream["sample_rate"])}"

      rates = for {_format, _stream, probe} <- held, rate <- [kilobits(probe)], rate, do: rate

      detail =
        cond do
          sampled != [] -> Enum.join(sampled, ", ")
          rates == [] -> nil
          Enum.min(rates) == Enum.max(rates) -> "#{Enum.min(rates)} kbps"
          true -> "#{Enum.min(rates)}–#{Enum.max(rates)} kbps"
        end

      Enum.join(Enum.reject([format, detail], &is_nil/1), " ")
    end)
  end

  # ffprobe states no depth as an absent field or as "0", which a lossy codec always does.
  defp bits(stream) do
    case stream["bits_per_raw_sample"] do
      nil -> nil
      "0" -> nil
      stated -> String.to_integer(stated)
    end
  end

  defp kilohertz(rate) do
    hertz = String.to_integer(rate)

    if rem(hertz, 1000) == 0,
      do: Integer.to_string(div(hertz, 1000)),
      else: :erlang.float_to_binary(hertz / 1000, decimals: 1)
  end

  defp kilobits(nil), do: nil

  defp kilobits(probe) do
    case Integer.parse(get_in(probe, ["format", "bit_rate"]) || "") do
      {bits, _rest} -> div(bits, 1000)
      :error -> nil
    end
  end

  # spec-04 §6.4: a release ripped to one file is divided where its cue sheet says, and a
  # release held as a file per track is numbered by each file's own track tag.
  defp positions_from(album) do
    case Music.companion(album.id, "cue_sheet") do
      nil -> :tags
      _sheet -> :cue_sheet
    end
  end

  # The release's own measurement where its bytes are one file, which analysis measures as
  # a whole. A release held as a file per track has no loudness of its own — integrated
  # loudness is gated over the signal, so it is not a figure the tracks' figures add up
  # to — and what there is to say is the range its tracks were measured across.
  defp loudness(%Album{original: nil, songs: songs}) do
    measured =
      songs
      |> Enum.map(& &1.id)
      |> Annotations.current_by_tool("measurements")
      |> Map.values()
      |> Enum.map(&Music.measure(&1, "loudness_lufs"))
      |> Enum.filter(&is_number/1)

    case measured do
      [] -> {:state, "not_yet_examined"}
      lufs -> {:across, Enum.min(lufs), Enum.max(lufs), length(lufs), length(songs)}
    end
  end

  defp loudness(%Album{id: id}) do
    case Music.measure(Annotations.current_by_tool([id], "measurements")[id], "loudness_lufs") do
      nil -> {:state, "not_yet_examined"}
      lufs -> {:whole, lufs}
    end
  end

  # The household's members who named a track, by the name each is known by.
  defp named_by(songs, profile) do
    songs
    |> Enum.map(& &1.named_by)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Resolution.resolve_many(profile)
    |> Map.new(fn {id, nomen} -> {id, nomen.nomen_string} end)
  end
end
