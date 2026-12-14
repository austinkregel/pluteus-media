defmodule Pluteus.Presentation.Generate do
  @moduledoc """
  Making a derivative from a master's bytes ([spec-10] §11).

  **The bytes are written before the row.** The order is: encode to the location the key
  derives from, measure the output, then record. A crash between the encode and the
  record leaves bytes with no row, which the next eviction pass reclaims.

  Every image derivative has its orientation applied and its metadata stripped
  (criterion 29). ffmpeg applies a JPEG's EXIF orientation on input, so no filter is
  added for it. `-map_metadata -1` strips the metadata, and where the source states a
  turn the derivative's axes are checked against it.
  """

  alias Pluteus.Annotations
  alias Pluteus.Archive
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Container
  alias Pluteus.Ingest.Probe
  alias Pluteus.Ingest.Registry, as: Formats
  alias Pluteus.Ingest.Streams
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Cues
  alias Pluteus.Presentation.Orientation
  alias Pluteus.Presentation.Registry
  alias Pluteus.Presentation.Text
  alias Pluteus.Presentation.Tiles
  alias Pluteus.Presentation.Waveform
  alias Pluteus.Storage
  alias Pluteus.Surfaces.Registry, as: Surfaces

  # ffmpeg is limited to two threads.
  @threads ~w(-threads 2)

  # An archive entry larger than this is refused as a page.
  @page_ceiling 64 * 1_024 * 1_024

  @doc """
  Generates one artefact, or records why it could not.

  An unknown profile, a subject with no master, or a profile that does not apply to
  the subject are all refusals rather than failures: nothing was asked for that could
  have been made.
  """
  @spec run(Ecto.UUID.t(), String.t(), non_neg_integer()) ::
          {:ok, Presentation.Asset.t()}
          | {:refused, atom()}
          | {:error, String.t(), map()}
  def run(subject_id, profile, ordinal \\ 0) do
    with {:ok, declared} <- declared(profile),
         true <- Presentation.applies?(declared, subject_id),
         %Asset{} = source <- Presentation.source_for(subject_id) do
      generate(subject_id, declared, source, ordinal)
    else
      :error -> {:refused, :unknown_profile}
      false -> {:refused, :profile_does_not_apply}
      nil -> {:refused, :no_master}
    end
  end

  defp declared(profile), do: Registry.profile(profile)

  # The version of each family's algorithm. Failures are recorded against it (spec-04 §9).
  @versions %{
    waveform: "1",
    trickplay: "1",
    pyramid: "1",
    key_frame: "1",
    image: "1",
    text: "4",
    text_track: "2"
  }

  @doc """
  The tool that makes a profile's artefacts, and its version (spec-04 §9, [spec-10] §5.2).
  """
  @spec tool(map()) :: {String.t(), String.t()}
  def tool(declared) do
    family =
      case family(declared) do
        {:text, _artefact} -> :text
        nil -> raise ArgumentError, "#{declared["name"]} is made by no generator"
        family -> family
      end

    {"pluteus-presentation-#{family}", Map.fetch!(@versions, family)}
  end

  # The family is read from the keys the profile declares. The three text artefacts are
  # told apart by name.
  defp family(%{"points" => _}), do: :waveform
  defp family(%{"points_per_second" => _}), do: :waveform
  defp family(%{"tile_columns" => _}), do: :trickplay
  defp family(%{"tile_size" => _}), do: :pyramid
  defp family(%{"proportion" => _}), do: :key_frame
  defp family(%{"cue_format" => _}), do: :text_track
  defp family(%{"width" => _}), do: :image
  defp family(%{"name" => "text-extracted"}), do: {:text, :extracted}
  defp family(%{"name" => "text-word-positions"}), do: {:text, :word_positions}
  defp family(%{"name" => "text-position-list"}), do: {:text, :position_list}
  defp family(_declared), do: nil

  defp generate(subject_id, declared, source, ordinal) do
    case family(declared) do
      :waveform -> waveform(subject_id, declared, source)
      :trickplay -> trickplay(subject_id, declared, source)
      :pyramid -> pyramid(subject_id, declared, source)
      :key_frame -> key_frame(subject_id, declared, source)
      # An ordinal is a page of an image and a track of a file's subtitles. The other
      # families are of the whole holding and take none.
      :image -> image(subject_id, declared, source, ordinal)
      :text_track -> text_track(subject_id, declared, source, ordinal)
      {:text, artefact} -> text(subject_id, declared, source, artefact)
      nil -> {:refused, :no_generator}
    end
  end

  defp image(subject_id, declared, %Asset{} = source, ordinal) do
    profile = Map.fetch!(declared, "name")
    extension = extension(Map.fetch!(declared, "format"))
    location = working(subject_id, declared, ordinal, extension)

    case shown(subject_id, declared, source, ordinal) do
      {:ok, from, scratch?} ->
        made = made(subject_id, declared, source, location, from, ordinal)
        if scratch?, do: Storage.delete(from)
        made

      {:error, kind, detail} ->
        failed(subject_id, profile, ordinal, location, kind, detail)
    end
  end

  defp made(subject_id, declared, source, location, from, ordinal) do
    profile = Map.fetch!(declared, "name")
    orientation = from |> Storage.leading(Orientation.head_bytes()) |> Orientation.of()

    with :ok <- encode(from, location, declared),
         {:ok, measured} <- measure(location),
         {:ok, dimensions} <- dimensions_of(location),
         :ok <- turned(from, dimensions, orientation) do
      {width, height} = dimensions

      record(subject_id, declared, source, location, measured, %{
        width: width,
        height: height,
        ordinal: ordinal,
        descriptor: descriptor(declared, orientation)
      })
    else
      {:error, kind, detail} -> failed(subject_id, profile, ordinal, location, kind, detail)
    end
  end

  # Which bytes this profile is made from. A holding carried by one file is that file. For
  # an archive the ordinal is the page, and the bytes are that page's entry (§11.6). A
  # holding whose class the profile serves only by its picture is drawn from that picture.
  defp shown(subject_id, declared, %Asset{format: format} = source, ordinal) do
    case {pictured_class?(subject_id, declared), Formats.archive_format(format), ordinal} do
      {true, _archive, 0} -> picture(subject_id, source)
      {true, _archive, page} -> {:error, "holding_has_no_pages", %{page: page}}
      {false, nil, 0} -> {:ok, source.location, false}
      {false, nil, page} -> {:error, "holding_has_no_pages", %{page: page}}
      {false, _archive, page} -> page(subject_id, source, page)
    end
  end

  defp pictured_class?(subject_id, declared) do
    {class, _kind} = Presentation.classification(subject_id)
    Atom.to_string(class) in Map.get(declared, "pictured_classes", [])
  end

  # The picture is copied out of the file as stored, then encoded as any still is. Its
  # orientation is read from its own bytes.
  defp picture(subject_id, source) do
    with {:ok, probe} <- probed(source),
         %{} = stream <- Streams.attached_picture(probe) || {:error, "picture_not_held", %{}} do
      at = Presentation.location_for(subject_id, scratch("picture"), 0, stream["codec_name"])
      target = Storage.path(at)
      File.mkdir_p!(Path.dirname(target))

      args =
        ~w(-loglevel error -nostdin -y -i) ++
          [Storage.path(source.location), "-map", "0:#{stream["index"]}", "-c", "copy"] ++
          ["-frames:v", "1", "-f", "image2", "-update", "1"] ++ @threads ++ [target]

      case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
        {_output, 0} -> {:ok, at, true}
        {output, status} -> {:error, "picture_not_copied", %{status: status, output: output}}
      end
    end
  end

  defp probed(source) do
    case Probe.probe(source.location) do
      {:ok, probe} -> {:ok, probe}
      {:error, reason} -> {:error, "source_unprobeable", %{reason: inspect(reason)}}
    end
  end

  # The entry is written under `presentation/`, used, and removed.
  defp page(subject_id, source, ordinal) do
    case Container.read(source.location) do
      {:ok, %{content: content}} ->
        taken(subject_id, source, Enum.at(content, ordinal), ordinal, length(content))

      {:error, refusal} ->
        {:error, "archive_unreadable", %{refusal: inspect(refusal)}}
    end
  end

  defp taken(_subject_id, _source, nil, ordinal, pages),
    do: {:error, "page_not_held", %{page: ordinal, pages: pages}}

  defp taken(subject_id, source, entry, ordinal, _pages) do
    case Archive.read(source.location, entry, @page_ceiling) do
      {:ok, bytes} ->
        at = Presentation.location_for(subject_id, scratch("page"), ordinal, extension_of(entry))
        Storage.put(at, bytes)

        {:ok, at, true}

      {:error, refusal} ->
        {:error, "page_unreadable", %{entry: entry, refusal: inspect(refusal)}}
    end
  end

  defp extension_of(entry), do: entry |> Path.extname() |> String.trim_leading(".")

  # Bytes copied out to make a derivative are named per run, so concurrent runs do not
  # share a file.
  defp scratch(kind), do: "#{kind}-#{Ecto.UUID.generate()}"

  # A run writes an artefact at a location of its own. A finished file is moved to the
  # artefact's location when its row is recorded.
  defp working(subject_id, declared, ordinal, extension),
    do: Presentation.location_for(subject_id, scratch(declared["name"]), ordinal, extension)

  # §11.2. Above §20's threshold the pyramid is built. Below it the profile is refused
  # (:below_the_tiling_threshold).
  #
  # dzsave names the entries inside the archive after the file it writes. The run writes
  # a file of the served name in a directory of its own, and removes the directory once
  # the file has been moved out of it or deleted.
  defp pyramid(subject_id, declared, %Asset{} = source) do
    profile = Map.fetch!(declared, "name")
    served_at = Presentation.location_for(subject_id, profile, 0, "zip")
    run = Path.rootname(working(subject_id, declared, 0, "zip"))
    location = Path.join(run, Path.basename(served_at))
    File.mkdir_p!(Storage.path(run))

    made =
      with {:ok, {width, height}} <- dimensions_of(source.location),
           true <- Tiles.tiled?(width, height),
           :ok <- Tiles.build(source.location, location),
           {:ok, measured} <- measure(location) do
        record(subject_id, declared, source, location, measured, %{
          width: width,
          height: height,
          descriptor: %{
            "tile_size" => Map.fetch!(declared, "tile_size"),
            "compliance_level" => Map.fetch!(declared, "compliance_level"),
            "extra_features" => Map.fetch!(declared, "extra_features"),
            "width" => width,
            "height" => height
          }
        })
      else
        false -> {:refused, :below_the_tiling_threshold}
        {:error, kind, detail} -> failed(subject_id, profile, 0, location, kind, detail)
      end

    :ok = File.rmdir(Storage.path(run))
    made
  end

  # §11.5. Each of the three is one reading of the publication, written in the form the
  # registry states: the text as text, the other two as JSON. Each artefact records the
  # reader that produced it in its descriptor.
  defp text(subject_id, declared, %Asset{} = source, artefact) do
    profile = Map.fetch!(declared, "name")
    extension = if artefact == :extracted, do: "txt", else: "json"
    location = working(subject_id, declared, 0, extension)
    class = Presentation.classification(subject_id) |> elem(0)

    with {:ok, read} <- read_text(source.location, class, artefact),
         :ok <- write(location, serialize(artefact, read)),
         {:ok, measured} <- measure(location) do
      record(subject_id, declared, source, location, measured, %{
        width: nil,
        height: nil,
        descriptor: text_descriptor(artefact, read)
      })
    else
      {:error, kind, detail} -> failed(subject_id, profile, 0, location, kind, detail)
    end
  end

  defp read_text(location, class, :extracted), do: Text.extracted(location, class)
  defp read_text(location, class, :word_positions), do: Text.word_positions(location, class)
  defp read_text(location, class, :position_list), do: Text.position_list(location, class)

  defp serialize(:extracted, %{text: text}), do: text
  defp serialize(:word_positions, %{words: words}), do: Jason.encode!(%{"words" => words})
  defp serialize(:position_list, index), do: Jason.encode!(index)

  defp text_descriptor(:extracted, %{text: text, source: source}),
    do: %{"source" => source, "characters" => String.length(text)}

  defp text_descriptor(:word_positions, %{words: words, source: source}),
    do: %{"source" => source, "words" => length(words), "units" => "percent"}

  defp text_descriptor(:position_list, index), do: index

  # §11.4. The peaks are written as JSON with the resolution beside them (criterion 30).
  defp waveform(subject_id, declared, %Asset{} = source) do
    profile = Map.fetch!(declared, "name")
    location = working(subject_id, declared, 0, "json")
    duration_ms = duration_of(source.location)

    points = Waveform.points(declared, duration_ms)

    with {:ok, peaks} <- Waveform.peaks(source.location, points, sample_rate(declared)),
         descriptor = waveform_descriptor(declared, duration_ms, peaks),
         :ok <- write(location, Jason.encode!(%{"resolution" => descriptor, "peaks" => peaks})),
         {:ok, measured} <- measure(location) do
      record(subject_id, declared, source, location, measured, %{
        width: nil,
        height: nil,
        descriptor: descriptor
      })
    else
      {:error, kind, detail} -> failed(subject_id, profile, 0, location, kind, detail)
    end
  end

  # §11.3. One still, taken at a proportion of the duration bounded at both ends.
  defp key_frame(subject_id, declared, %Asset{} = source) do
    profile = Map.fetch!(declared, "name")
    location = working(subject_id, declared, 0, "jpg")
    at_ms = frame_position(declared, duration_of(source.location))

    with :ok <- still_at(source.location, location, declared, at_ms),
         {:ok, measured} <- measure(location),
         {:ok, {width, height}} <- dimensions_of(location) do
      record(subject_id, declared, source, location, measured, %{
        width: width,
        height: height,
        descriptor: %{
          "width" => Map.fetch!(declared, "width"),
          "taken_at_ms" => at_ms,
          "format" => Map.fetch!(declared, "format")
        }
      })
    else
      {:error, kind, detail} -> failed(subject_id, profile, 0, location, kind, detail)
    end
  end

  # §11.3. Frames at a fixed interval, tiled, with the index a client needs to map a time
  # to a tile and a rectangle within it.
  defp trickplay(subject_id, declared, %Asset{} = source) do
    profile = Map.fetch!(declared, "name")
    location = working(subject_id, declared, 0, "jpg")
    duration_ms = duration_of(source.location)
    interval_ms = Map.fetch!(declared, "frame_interval_ms")
    columns = Map.fetch!(declared, "tile_columns")
    rows = Map.fetch!(declared, "tile_rows")

    frames = div(duration_ms, interval_ms)

    # A recording shorter than one interval has no frames at that interval, and is refused.
    with true <- frames > 0,
         :ok <- sheet(source.location, location, declared, frames),
         {:ok, measured} <- measure(location),
         {:ok, {width, height}} <- dimensions_of(location) do
      record(subject_id, declared, source, location, measured, %{
        width: width,
        height: height,
        descriptor: %{
          "frame_interval_ms" => interval_ms,
          "frame_width" => Map.fetch!(declared, "frame_width"),
          "tile_columns" => columns,
          "tile_rows" => rows,
          "frames" => min(frames, columns * rows),
          "format" => Map.fetch!(declared, "format")
        }
      })
    else
      false -> {:refused, :shorter_than_one_interval}
      {:error, kind, detail} -> failed(subject_id, profile, 0, location, kind, detail)
    end
  end

  # §11.5. The ordinal is the track's place among all subtitle tracks, pictures included.
  defp text_track(subject_id, declared, %Asset{} = source, ordinal) do
    case subtitle_tracks(source) do
      {:ok, tracks} ->
        case Enum.find(tracks, &(&1.ordinal == ordinal)) do
          nil ->
            {:refused, :no_such_track}

          %{pictures?: true} ->
            {:refused, :track_of_pictures}

          asked ->
            others = unread(subject_id, declared, source, List.delete(tracks, asked))
            lifted(subject_id, declared, source, asked, others)
        end

      {:error, kind, detail} ->
        untracked(subject_id, declared, ordinal, kind, detail)
    end
  end

  defp subtitle_tracks(source) do
    with {:ok, probe} <- probed(source) do
      tracks =
        probe
        |> Map.fetch!("streams")
        |> Enum.filter(&(&1["codec_type"] == "subtitle"))
        |> Enum.with_index(fn stream, ordinal ->
          codec = Map.fetch!(stream, "codec_name")

          %{
            ordinal: ordinal,
            index: Map.fetch!(stream, "index"),
            codec: codec,
            pictures?: Surfaces.image_subtitle?(codec)
          }
        end)

      {:ok, tracks}
    end
  end

  # Reading one track reads the whole file, so every other text track neither held nor
  # failed is read in the same pass.
  defp unread(subject_id, declared, source, tracks) do
    %{held: held, failed: failed} =
      Presentation.ordinals(subject_id, Map.fetch!(declared, "name"))

    Enum.reject(tracks, fn %{ordinal: ordinal} = track ->
      track.pictures? or MapSet.member?(failed, ordinal) or
        (is_map_key(held, ordinal) and Presentation.current?(held[ordinal], source.digest))
    end)
  end

  # ffmpeg stops at the first track it cannot read. When a pass over several fails, the
  # track asked for is read on its own.
  defp lifted(subject_id, declared, source, asked, others) do
    scripts =
      for track <- [asked | others],
          do: {track, working(subject_id, declared, track.ordinal, "ass")}

    lifted =
      with :ok <- lift(subject_id, source, scripts) do
        for {track, script} <- scripts,
            do: converted(subject_id, declared, source, track, script)
      end

    for {_track, script} <- scripts, do: Storage.delete(script)

    case lifted do
      [made | _others] -> made
      {:error, _, _} when others != [] -> lifted(subject_id, declared, source, asked, [])
      {:error, kind, detail} -> untracked(subject_id, declared, asked.ordinal, kind, detail)
    end
  end

  defp untracked(subject_id, declared, ordinal, kind, detail) do
    location = working(subject_id, declared, ordinal, "vtt")
    failed(subject_id, Map.fetch!(declared, "name"), ordinal, location, kind, detail)
  end

  # An SSA or ASS track is copied, which keeps its header. Any other codec is written as ASS.
  # Times are the file's own (-copyts).
  defp lift(subject_id, source, [{_track, first} | _rest] = scripts) do
    first |> Storage.path() |> Path.dirname() |> File.mkdir_p!()

    outputs =
      Enum.flat_map(scripts, fn {track, script} ->
        codec = if track.codec in ["ass", "ssa"], do: "copy", else: "ass"

        ["-map", "0:#{track.index}", "-c:s", codec] ++
          @threads ++ ["-f", "ass", Storage.path(script)]
      end)

    args =
      ~w(-loglevel error -nostdin -y -copyts -i) ++ [Storage.path(source.location) | outputs]

    case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
      {_output, 0} ->
        :ok

      {output, status} ->
        {:error, unread_kind(subject_id, source), %{status: status, output: output}}
    end
  end

  # ffmpeg stops on a subtitle file of its own that is neither UTF-8 nor UTF-16.
  defp unread_kind(subject_id, source) do
    with {:companion, "subtitles"} <- Presentation.classification(subject_id),
         false <- source.location |> Storage.path() |> File.read!() |> String.valid?() do
      "subtitles_not_utf8"
    else
      _a_video_or_utf8 -> "subtitles_not_read"
    end
  end

  defp converted(subject_id, declared, source, track, script) do
    location = working(subject_id, declared, track.ordinal, "vtt")

    with {:ok, %{text: text, cues: cues}} <- cues(File.read!(Storage.path(script))),
         :ok <- write(location, text),
         {:ok, measured} <- measure(location) do
      record(subject_id, declared, source, location, measured, %{
        width: nil,
        height: nil,
        ordinal: track.ordinal,
        descriptor: %{"cues" => cues, "codec" => track.codec}
      })
    else
      {:error, kind, detail} ->
        profile = Map.fetch!(declared, "name")
        failed(subject_id, profile, track.ordinal, location, kind, detail)
    end
  end

  defp cues(script) do
    if String.valid?(script) do
      with {:error, what} <- Cues.webvtt(script),
           do: {:error, "subtitles_not_understood", %{reason: what}}
    else
      {:error, "subtitles_not_utf8", %{}}
    end
  end

  # The scale keeps the aspect ratio and never enlarges the source. `iw` is the decoded
  # width, which is already the turned one where an orientation was applied.
  defp encode(source, location, declared) do
    target = Storage.path(location)
    File.mkdir_p!(Path.dirname(target))

    width = Map.fetch!(declared, "width")

    args =
      ~w(-loglevel error -nostdin -y -i) ++
        [Storage.path(source)] ++
        ["-vf", "scale=w=min(#{width}\\,iw):h=-2"] ++
        ["-frames:v", "1", "-update", "1", "-map_metadata", "-1"] ++
        @threads ++
        quality(declared) ++
        [target]

    case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> {:error, "derivative_not_generated", %{status: status, output: output}}
    end
  end

  # Where the source states a quarter turn, the derivative's long axis must be the
  # other one. A square source says nothing either way and is not checked.
  defp turned(source, dimensions, orientation) do
    if Orientation.turns?(orientation),
      do: exchanged(source, dimensions, orientation),
      else: :ok
  end

  defp exchanged(source, {width, height}, orientation) do
    case stored_dimensions(source) do
      nil -> :ok
      {same, same} -> :ok
      stored -> compare(stored, {width, height}, orientation)
    end
  end

  defp compare({stored_width, stored_height}, {width, height}, orientation) do
    if landscape?(width, height) == landscape?(stored_width, stored_height) do
      {:error, "orientation_not_applied",
       %{
         orientation: orientation,
         stored: "#{stored_width}x#{stored_height}",
         derivative: "#{width}x#{height}"
       }}
    else
      :ok
    end
  end

  # A probe reports the dimensions as stored, before any orientation is applied.
  defp stored_dimensions(location) do
    case Probe.probe(location) do
      {:ok, probe} -> Streams.dimensions(probe)
      {:error, _unprobeable} -> nil
    end
  end

  defp landscape?(width, height), do: width > height

  defp quality(%{"quality" => quality}) when is_integer(quality) do
    # ffmpeg's mjpeg scale runs from 2 (best) to 31 (worst); the registry states a
    # percentage.
    ["-q:v", Integer.to_string(round(2 + (100 - quality) / 100 * 29))]
  end

  defp quality(_stating_none), do: []

  defp measure(location) do
    case Catalog.measure(location) do
      {:ok, measured} -> {:ok, measured}
      {:error, reason} -> {:error, "derivative_unreadable", %{reason: inspect(reason)}}
    end
  end

  defp dimensions_of(location) do
    case Probe.probe(location) do
      {:ok, probe} ->
        case Streams.dimensions(probe) do
          nil -> {:error, "derivative_has_no_geometry", %{location: location}}
          dimensions -> {:ok, dimensions}
        end

      {:error, reason} ->
        {:error, "derivative_unprobeable", %{reason: inspect(reason)}}
    end
  end

  # What the artefact declares about itself (criterion 30).
  defp descriptor(declared, orientation) do
    %{
      "width" => Map.fetch!(declared, "width"),
      "format" => Map.fetch!(declared, "format"),
      "orientation_applied" => orientation || 1
    }
  end

  defp extension("jpeg"), do: "jpg"
  defp extension("webp"), do: "webp"
  defp extension("png"), do: "png"

  defp media_type(%{"media_type" => media_type}), do: media_type
  defp media_type(%{"format" => format}), do: image_media_type(format)

  defp image_media_type("jpeg"), do: "image/jpeg"
  defp image_media_type("webp"), do: "image/webp"
  defp image_media_type("png"), do: "image/png"

  # The one place a row is written. The finished file is moved to the artefact's location
  # first.
  defp record(subject_id, declared, %Asset{} = source, working, measured, own) do
    profile = Map.fetch!(declared, "name")
    ordinal = Map.get(own, :ordinal, 0)
    extension = working |> Path.extname() |> String.trim_leading(".")
    location = Presentation.location_for(subject_id, profile, ordinal, extension)
    :ok = Storage.rename(working, location)

    Presentation.record(%{
      subject_id: subject_id,
      profile: profile,
      ordinal: ordinal,
      location: location,
      media_type: media_type(declared),
      size: measured.size,
      digest: measured.digest,
      digest_algorithm: measured.digest_algorithm,
      width: own.width,
      height: own.height,
      descriptor: own.descriptor,
      source_asset_id: source.id,
      source_digest: source.digest,
      generated_at: DateTime.utc_now(),
      last_served_at: DateTime.utc_now()
    })
  end

  # The finding names subject, profile and ordinal (§11.6), and the tool and its version.
  defp failed(subject_id, profile, ordinal, location, kind, detail) do
    _ = Storage.delete(location)

    {:ok, declared} = declared(profile)
    {tool, version} = tool(declared)
    {:ok, tool_version} = Annotations.record_tool_version(tool, version)

    Ingest.record_finding(%{
      stage: :normalize,
      kind: kind,
      permanent: false,
      detail: Map.merge(detail, %{subject: subject_id, profile: profile, ordinal: ordinal}),
      input_id: subject_id,
      tool_version_id: tool_version.id
    })

    {:error, kind, detail}
  end

  defp write(location, bytes) do
    target = Storage.path(location)
    File.mkdir_p!(Path.dirname(target))

    case File.write(target, bytes) do
      :ok -> :ok
      {:error, reason} -> {:error, "derivative_not_written", %{reason: inspect(reason)}}
    end
  end

  # Returns 0 where the container states no duration or cannot be probed. §11.4's point
  # count and §11.3's interval are measured along the duration.
  defp duration_of(location) do
    case Probe.probe(location) do
      {:ok, probe} ->
        case get_in(probe, ["format", "duration"]) do
          nil -> 0
          _stated -> Streams.duration_ms(probe)
        end

      {:error, _unprobeable} ->
        0
    end
  end

  defp sample_rate(declared), do: Map.fetch!(declared, "sample_rate")

  defp waveform_descriptor(declared, duration_ms, peaks) do
    declared
    |> Map.take(["points", "points_per_second", "bits", "channels"])
    |> Map.merge(%{"duration_ms" => duration_ms, "points_measured" => length(peaks)})
  end

  # §20's proportion, bounded at both ends.
  defp frame_position(declared, duration_ms) do
    proportion = Map.fetch!(declared, "proportion")
    minimum = Map.fetch!(declared, "minimum_ms")
    maximum = Map.fetch!(declared, "maximum_ms")

    duration_ms
    |> Kernel.*(proportion)
    |> round()
    |> max(0)
    |> min(maximum)
    |> then(fn at ->
      if duration_ms > minimum, do: max(at, min(minimum, duration_ms)), else: 0
    end)
  end

  defp still_at(source, location, declared, at_ms) do
    target = Storage.path(location)
    File.mkdir_p!(Path.dirname(target))

    width = Map.fetch!(declared, "width")

    args =
      ~w(-loglevel error -nostdin -y -ss) ++
        [format_seconds(at_ms), "-i", Storage.path(source)] ++
        ["-vf", "scale=w=min(#{width}\\,iw):h=-2", "-frames:v", "1", "-update", "1"] ++
        ["-map_metadata", "-1"] ++ @threads ++ [target]

    case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> {:error, "key_frame_not_taken", %{status: status, output: output}}
    end
  end

  defp sheet(source, location, declared, frames) do
    target = Storage.path(location)
    File.mkdir_p!(Path.dirname(target))

    interval_ms = Map.fetch!(declared, "frame_interval_ms")
    width = Map.fetch!(declared, "frame_width")
    columns = Map.fetch!(declared, "tile_columns")
    rows = Map.fetch!(declared, "tile_rows")

    chain =
      "fps=1/#{interval_ms / 1000}," <>
        "scale=w=#{width}:h=-2," <>
        "tile=#{columns}x#{rows}"

    args =
      ~w(-loglevel error -nostdin -y -i) ++
        [Storage.path(source)] ++
        ["-vf", chain, "-frames:v", "1", "-update", "1", "-map_metadata", "-1"] ++
        @threads ++ [target]

    case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
      {_output, 0} ->
        :ok

      {output, status} ->
        {:error, "trickplay_not_tiled", %{status: status, output: output, frames: frames}}
    end
  end

  defp format_seconds(milliseconds), do: :erlang.float_to_binary(milliseconds / 1000, decimals: 3)
end
