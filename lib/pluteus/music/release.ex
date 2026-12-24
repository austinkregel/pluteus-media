defmodule Pluteus.Music.Release do
  @moduledoc "A release as the surface it is played on shows it."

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

  @doc "What the release surface shows of one album, under one principal's queue."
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

  defp titles(songs, profile) do
    unnamed = for %Song{title: nil, id: id} <- songs, do: id
    composed = ComposedName.for_many(Repo.all(from r in Res, where: r.id in ^unnamed), profile)

    Map.new(songs, fn song -> {song.id, song.title || Map.fetch!(composed, song.id)} end)
  end

  defp held(%Album{original: nil, songs: songs}), do: Enum.count(songs, & &1.original)
  defp held(%Album{songs: songs}), do: length(songs)

  defp refused(songs) do
    for song <- songs,
        {:error, refusal} <- [Playback.for_manifestation(song.id)],
        into: %{},
        do: {song.id, refusal}
  end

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

  defp issuers(release_id, profile) do
    agents = Catalog.in_force(release_id, Refinements.name!("issued-by"))
    names = Resolution.resolve_many(agents, profile)

    for agent <- agents, names[agent], do: %{id: agent, name: names[agent].nomen_string}
  end

  defp carriers(release_id) do
    scheme = Registry.carrier_scheme()

    for %{part_id: medium} <- Catalog.parts_of(release_id),
        carrier <- [Catalog.category_of(medium, scheme)],
        carrier,
        uniq: true,
        do: carrier
  end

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

  @doc "What a tool measured of one track, with the tool and version that measured it."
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

        shown = ~w(tempo_bpm key_pitch_class loudness_lufs)

        by =
          for {tool, %{version: version, body: body}} <- Enum.sort(by_tool),
              Enum.any?(shown, &Map.has_key?(body, &1)),
              do: "#{tool} #{version}"

        if by == [], do: nil, else: Map.put(figures, :by, by)
    end
  end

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

  defp queued_at(work_id, principal_id, profile) do
    {entries, _index} = Playback.queue_for(work_id, principal_id, profile)

    entries |> Enum.with_index() |> Map.new(fn {entry, index} -> {entry.res_id, index} end)
  end

  defp artists(artists) do
    kinds =
      Repo.all(from r in Res, where: r.id in ^Enum.map(artists, & &1.id), select: {r.id, r.kind})
      |> Map.new()

    for artist <- artists,
        do: %{id: artist.id, name: artist.name, kind: Map.fetch!(kinds, artist.id)}
  end

  defp length_ms(songs) do
    lengths = Enum.map(songs, &song_ms/1)

    if lengths != [] and Enum.all?(lengths, &is_integer/1), do: Enum.sum(lengths)
  end

  @doc "How long one track runs, in milliseconds, or nil where neither its region nor its file says."
  @spec song_ms(Song.t()) :: non_neg_integer() | nil
  def song_ms(%Song{extent: {from, to}}), do: to - from
  def song_ms(%Song{extent: nil, probe: probe}), do: Streams.duration_ms(probe)

  defp originals(%Album{original: nil, songs: songs}),
    do: songs |> Enum.map(& &1.original) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)

  defp originals(%Album{original: original}), do: [original]

  defp held_as(%Album{original: nil, songs: songs}) do
    songs
    |> Enum.filter(& &1.original)
    |> Enum.map(&{Registry.format_name(&1.original.format), audio_stream(&1.probe), &1.probe})
    |> described()
  end

  defp held_as(%Album{original: original, probe: probe}) do
    described([{Registry.format_name(original.format), audio_stream(probe), probe}])
  end

  @doc "What one song's bytes arrived as, such as \"FLAC 16/44.1\", or nil where no file of its own is held."
  @spec song_held_as(Song.t()) :: String.t() | nil
  def song_held_as(%Song{original: nil}), do: nil

  def song_held_as(%Song{original: original, probe: probe}) do
    [said] = described([{Registry.format_name(original.format), audio_stream(probe), probe}])
    said
  end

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

  defp positions_from(album) do
    case Music.companion(album.id, "cue_sheet") do
      nil -> :tags
      _sheet -> :cue_sheet
    end
  end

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

  defp named_by(songs, profile) do
    songs
    |> Enum.map(& &1.named_by)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Resolution.resolve_many(profile)
    |> Map.new(fn {id, nomen} -> {id, nomen.nomen_string} end)
  end
end
