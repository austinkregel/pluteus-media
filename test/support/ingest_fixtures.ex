defmodule Pluteus.IngestFixtures do
  @moduledoc "Inboxes, real media made by ffmpeg from its own test sources, and passes over them."

  import Ecto.Query
  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.StorageFixtures

  @settle 60

  @doc "A fresh, empty inbox, removed when the test exits."
  @spec inbox!() :: Path.t()
  def inbox! do
    root =
      :pluteus
      |> Application.fetch_env!(Pluteus.Ingest)
      |> Keyword.fetch!(:inbox)

    inbox = Path.join(root, "p#{System.pid()}-t#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    File.mkdir!(inbox)
    on_exit(fn -> File.rm_rf!(inbox) end)
    inbox
  end

  @doc "Bytes nothing can decode, the same on every run from a fixed seed."
  @spec undecodable(pos_integer()) :: binary()
  def undecodable(length) do
    {bytes, _state} =
      Enum.map_reduce(1..length, :rand.seed_s(:exsss, {17, 23, 42}), fn _byte, state ->
        {value, next} = :rand.uniform_s(256, state)
        {value - 1, next}
      end)

    :binary.list_to_bin(bytes)
  end

  @doc "A directory name no other test uses, to drop a set of files under."
  @spec unique_prefix() :: String.t()
  def unique_prefix, do: "t#{System.unique_integer([:positive])}"

  @doc "An NES cartridge dump in the iNES container, its banks filled with one byte."
  @spec ines_rom(binary()) :: binary()
  def ines_rom(fill) when byte_size(fill) == 1 do
    header = "NES\x1a" <> <<1, 1, 0, 0>> <> :binary.copy(<<0>>, 8)

    header <> :binary.copy(fill, 16_384) <> :binary.copy(fill, 8_192)
  end

  @doc "A comic archive as a ZIP, which is what a `.cbz` is, holding the entries given."
  @spec cbz([{String.t(), binary()}]) :: binary()
  def cbz(entries) do
    files = for {name, bytes} <- entries, do: {String.to_charlist(name), bytes}

    {:ok, {_name, archive}} = :zip.create(~c"comic.cbz", files, [:memory])

    archive
  end

  @doc "A page of a comic: one small image, distinct per page."
  @spec comic_page(pos_integer()) :: binary()
  def comic_page(number), do: StorageFixtures.png("page #{number}")

  @doc "A reading in an MP4 container, with the chapters and cover given."
  @spec reading(keyword()) :: binary()
  def reading(opts) do
    tags =
      Map.merge(
        %{"genre" => "Audiobook", "album" => opts[:book] || "A Wizard of Earthsea"},
        Map.new(opts[:tags] || %{})
      )

    media!(:m4b,
      duration: opts[:duration] || 6,
      chapters: opts[:chapters],
      tags: tags,
      art: opts[:art]
    )
  end

  @doc "A comic's metadata document, stating the fields given."
  @spec comic_info(keyword()) :: binary()
  def comic_info(fields) do
    elements = for {name, value} <- fields, do: "  <#{name}>#{value}</#{name}>"

    """
    <?xml version="1.0" encoding="utf-8"?>
    <ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
    #{Enum.join(elements, "\n")}
    </ComicInfo>
    """
  end

  @doc "An EPUB holding `package` as its package document and one chapter."
  @spec epub(String.t()) :: binary()
  def epub(package) do
    container = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
      <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

    chapter = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml"><body><p>The first chapter.</p></body></html>
    """

    entries = [
      {~c"mimetype", "application/epub+zip"},
      {~c"META-INF/container.xml", container},
      {~c"OEBPS/content.opf", package},
      {~c"OEBPS/ch01.html", chapter}
    ]

    {:ok, {_name, bytes}} = :zip.create(~c"book.epub", entries, [:memory, {:uncompress, :all}])
    bytes
  end

  @doc "A package document stating the identifiers and refinements given."
  @spec package([{String.t(), String.t()}], [String.t()]) :: String.t()
  def package(identifiers, refinements \\ []) do
    stated =
      Enum.map_join(identifiers, "\n", fn {value, attributes} ->
        "<dc:identifier #{attributes}>#{value}</dc:identifier>"
      end)

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
        <dc:title>A book</dc:title>
        #{stated}
        #{Enum.join(refinements, "\n")}
      </metadata>
      <manifest><item id="ch01" href="ch01.html" media-type="application/xhtml+xml"/></manifest>
      <spine><itemref idref="ch01"/></spine>
    </package>
    """
  end

  @doc "Writes bytes into the inbox at a relative path."
  @spec drop!(Path.t(), String.t(), binary()) :: Path.t()
  def drop!(inbox, relative, bytes) do
    path = Path.join(inbox, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  @doc "Two passes a settle interval apart, returning the second pass's report."
  @spec acquire_settled!(Path.t(), DateTime.t()) :: map()
  def acquire_settled!(inbox, from \\ DateTime.utc_now()) do
    first = pass!(inbox, from)
    second = pass!(inbox, DateTime.add(from, @settle, :second))
    %{second | files: first.files ++ second.files, recovered: first.recovered ++ second.recovered}
  end

  @doc "One pass over the inbox at a given moment."
  @spec pass!(Path.t(), DateTime.t()) :: map()
  def pass!(inbox, now) do
    report = Ingest.acquire(inbox, now: now, settle_seconds: @settle)

    for {_path, {:acquired, {id, _outcome}}} <- report.files do
      cleanup(id)
    end

    report
  end

  @doc "The acquisition identifiers a report says were created."
  @spec acquired(map()) :: [Ecto.UUID.t()]
  def acquired(report), do: for({_path, {:acquired, {id, _}}} <- report.files, do: id)

  @doc "One placement pass over an inbox, raising where an acquisition is left unplaced."
  @spec place_all!(Path.t()) :: [{Ecto.UUID.t(), term()}]
  def place_all!(inbox) do
    outcomes = Place.place_due(inbox)

    examined =
      from f in Ingest.Finding,
        where: f.stage == :examine and is_nil(f.cleared_at),
        select: f.acquisition_id

    left =
      Repo.all(
        from a in Acquisition,
          where: a.state != :placed,
          where: a.id not in subquery(examined)
      )

    case left do
      [] -> outcomes
      left -> raise "ingest left #{length(left)} acquisition(s) unplaced:\n" <> account(left)
    end
  end

  defp account(unplaced) do
    Enum.map_join(unplaced, "\n", fn acquisition ->
      "  #{acquisition.inbox_path} is #{acquisition.state}" <>
        Enum.map_join(Ingest.findings_for_acquisition(acquisition.id), "", fn finding ->
          "\n    #{finding.stage} #{finding.kind}: " <>
            inspect(finding.detail, limit: :infinity, printable_limit: 4_000)
        end)
    end)
  end

  @doc "Removes an identifier's bytes when the test exits."
  @spec cleanup(Ecto.UUID.t()) :: :ok
  def cleanup(id) do
    location = Ingest.location_for(id)
    on_exit(fn -> Storage.delete(location) end)
  end

  @doc "The bytes of a media file made by ffmpeg from the recipe named."
  @spec media!(atom(), keyword()) :: binary()
  def media!(recipe, opts \\ []) do
    dir = Path.join(System.tmp_dir!(), "pluteus-media-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      out = Path.join(dir, output_name(recipe))
      ffmpeg!(args(recipe, opts, dir) ++ [out])
      File.read!(out)
    after
      File.rm_rf!(dir)
    end
  end

  defp output_name(:flac), do: "out.flac"
  defp output_name(:cd_flac), do: "out.flac"
  defp output_name(:bursts), do: "out.flac"
  defp output_name(:mp3), do: "out.mp3"
  defp output_name(:opus), do: "out.opus"
  defp output_name(:wav), do: "out.wav"
  defp output_name(:alac), do: "out.m4a"
  defp output_name(:m4b), do: "out.m4b"
  defp output_name(:film), do: "out.mkv"
  defp output_name(:film_remuxed), do: "out.mkv"
  defp output_name(:ffv1), do: "out.mkv"
  defp output_name(:x264_444), do: "out.mkv"
  defp output_name(:png), do: "out.png"
  defp output_name(:jpeg), do: "out.jpg"
  defp output_name(:large_still), do: "out.png"

  defp args(:flac, opts, dir) do
    {picture, mapped, _after_picture} = picture(opts[:art], dir)

    tone(opts) ++ picture ++ mapped ++ ["-c:a", "flac"] ++ tags(stated(opts))
  end

  defp args(:cd_flac, opts, _dir) do
    samples = Keyword.fetch!(opts, :sectors) * 588
    seconds = div(samples, 44_100) + 1

    ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=#{seconds}"] ++
      ["-ac", "2", "-af", "atrim=end_sample=#{samples}", "-c:a", "flac"] ++
      tags(opts[:tags] || %{})
  end

  defp args(:mp3, opts, _dir),
    do: tone(opts) ++ ["-c:a", "libmp3lame"] ++ tags(stated(opts))

  defp args(:opus, opts, _dir),
    do: tone(opts) ++ ["-c:a", "libopus"] ++ tags(stated(opts))

  defp args(:bursts, _opts, _dir) do
    expression = "0.4*sin(2*PI*1000*t)*lt(mod(t,1.0),0.12)"
    ["-f", "lavfi", "-i", "aevalsrc=exprs='#{expression}':s=48000:d=5.3"]
  end

  defp args(:wav, opts, _dir), do: tone(opts)

  defp args(:alac, opts, dir) do
    {picture, mapped, _after_picture} = picture(opts[:art], dir)

    tone(opts) ++ picture ++ mapped ++ ["-c:a", "alac"] ++ tags(stated(opts))
  end

  defp args(:m4b, opts, dir) do
    {picture, mapped, after_picture} = picture(opts[:art], dir)
    every_key = if opts[:art], do: [], else: ["-movflags", "use_metadata_tags"]

    tone(opts) ++
      picture ++
      chapters(opts[:chapters], dir, after_picture) ++
      mapped ++
      ["-c:a", "aac"] ++ every_key ++ tags(opts[:tags] || %{})
  end

  defp args(:film, opts, dir) do
    audio = Keyword.get(opts, :audio, [{"rus", "flac", nil}, {"eng", "aac", "comment"}])
    titles = Keyword.get(opts, :track_titles, [])
    duration = Keyword.get(opts, :duration, 1)

    {subtitle_inputs, subtitle_streams} =
      subtitles(Keyword.get(opts, :subtitles, []), dir, length(audio) + 1)

    inputs =
      audio
      |> Enum.with_index()
      |> Enum.flat_map(fn {_stream, index} ->
        ["-f", "lavfi", "-i", "sine=frequency=#{300 + index * 100}:duration=#{duration}"]
      end)

    maps = Enum.flat_map(0..length(audio), &["-map", "#{&1}"])

    streams =
      audio
      |> Enum.with_index()
      |> Enum.flat_map(fn {{language, codec, disposition}, index} ->
        ["-c:a:#{index}", codec, "-metadata:s:a:#{index}", "language=#{language}"] ++
          ["-disposition:a:#{index}", disposition || "0"] ++
          track_title(index, Enum.at(titles, index))
      end)

    moving(opts) ++
      inputs ++
      subtitle_inputs ++
      maps ++
      ["-c:v", "libx264", "-pix_fmt", "yuv420p"] ++
      streams ++
      subtitle_streams ++
      ["-t", "#{duration}", "-output_ts_offset", "#{Keyword.get(opts, :starting_at, 0)}"]
  end

  defp args(:film_remuxed, _opts, dir) do
    film = Path.join(dir, "film.mkv")
    ffmpeg!(args(:film, [], dir) ++ [film])

    ["-i", film, "-map", "0:2", "-map", "0:1", "-map", "0:0", "-c:v", "copy", "-c:a", "pcm_s16le"] ++
      ["-disposition:a:0", "comment", "-disposition:a:1", "default"]
  end

  defp args(:ffv1, opts, dir),
    do: moving(opts) ++ chapters(opts[:chapters], dir) ++ ["-c:v", "ffv1"]

  defp args(:x264_444, _opts, _dir), do: moving() ++ ["-c:v", "libx264", "-pix_fmt", "yuv444p"]
  defp args(:png, opts, _dir), do: still(opts)
  defp args(:jpeg, opts, _dir), do: still(opts)

  defp args(:large_still, _opts, _dir),
    do: ["-f", "lavfi", "-i", "testsrc=size=4100x4000", "-frames:v", "1"]

  defp stated(opts) do
    given = Map.new(opts[:tags] || %{})

    if opts[:untagged], do: given, else: Map.merge(%{"album" => "A release"}, given)
  end

  defp tone(opts) do
    frequency = Keyword.get(opts, :frequency, 440)
    duration = Keyword.get(opts, :duration, 2)
    ["-f", "lavfi", "-i", "sine=frequency=#{frequency}:duration=#{duration}"]
  end

  defp moving(opts \\ []) do
    duration = Keyword.get(opts, :duration, 1)
    ["-f", "lavfi", "-i", "testsrc=duration=#{duration}:size=64x48:rate=5"]
  end

  defp still(opts \\ []) do
    size = Keyword.get(opts, :size, "64x48")
    ["-f", "lavfi", "-i", "testsrc=size=#{size}", "-frames:v", "1"]
  end

  defp tags(tags),
    do: Enum.flat_map(tags, fn {key, value} -> ["-metadata", "#{key}=#{value}"] end)

  defp subtitles(scripts, dir, input) do
    {inputs, streams} =
      scripts
      |> Enum.with_index()
      |> Enum.map(fn {{language, disposition, script}, index} ->
        {name, bytes, codec} = subtitle(script)
        path = Path.join(dir, "subtitles-#{index}.#{name}")
        File.write!(path, bytes)

        {["-i", path],
         ["-map", "#{input + index}", "-c:s:#{index}", codec] ++
           ["-metadata:s:s:#{index}", "language=#{language}"] ++
           ["-disposition:s:#{index}", disposition || "0"]}
      end)
      |> Enum.unzip()

    {Enum.concat(inputs), Enum.concat(streams)}
  end

  defp subtitle(:pictures), do: {"sup", pgs(), "copy"}
  defp subtitle("[Script Info]" <> _ = script), do: {"ass", script, "copy"}
  defp subtitle(script), do: {"srt", script, "srt"}

  defp pgs do
    for {at, number} <- [{0, 0}, {45_000, 1}], into: <<>> do
      composition = <<64::16, 48::16, 0x10, number::16, 0x80, 0, 0, 0>>

      <<"PG", at::32, 0::32, 0x16, byte_size(composition)::16, composition::binary>> <>
        <<"PG", at::32, 0::32, 0x80, 0::16>>
    end
  end

  defp track_title(_index, nil), do: []
  defp track_title(index, title), do: ["-metadata:s:a:#{index}", "title=#{title}"]

  defp picture(nil, _dir), do: {[], [], 1}

  defp picture(true, dir) do
    art = Path.join(dir, "art.jpg")
    ffmpeg!(still() ++ [art])

    {["-i", art],
     ["-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic"], 2}
  end

  defp chapters(chapters, dir, input \\ 1)

  defp chapters(nil, _dir, _input), do: []

  defp chapters(chapters, dir, input) do
    path = Path.join(dir, "chapters.txt")

    body =
      Enum.map_join(chapters, "\n", fn {title, {from_ms, to_ms}} ->
        """
        [CHAPTER]
        TIMEBASE=1/1000
        START=#{from_ms}
        END=#{to_ms}
        title=#{title}
        """
      end)

    File.write!(path, ";FFMETADATA1\n" <> body)

    ["-i", path, "-map_metadata", "#{input}", "-map_chapters", "#{input}"]
  end

  defp ffmpeg!(args) do
    arguments = ["-loglevel", "error", "-y", "-threads", "2" | args]

    case System.cmd("ffmpeg", arguments, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> raise "ffmpeg exited #{status}: #{output}"
    end
  end

  @doc "A one-page PDF, written by hand."
  @spec pdf() :: binary()
  def pdf do
    """
    %PDF-1.4
    1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
    2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
    3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 10 10]>>endobj
    trailer<</Root 1 0 R>>
    %%EOF
    """
  end

  @doc "A scan of dark words on white paper, large enough for OCR."
  @spec words_on_paper(String.t()) :: binary()
  def words_on_paper(words \\ "Dear Ada") do
    dir = Path.join(System.tmp_dir!(), "pluteus-scan-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      out = Path.join(dir, "scan.png")

      ffmpeg!([
        "-f",
        "lavfi",
        "-i",
        "color=c=white:s=600x200,drawtext=text='#{words}':fontcolor=black:fontsize=64:x=40:y=60",
        "-frames:v",
        "1",
        out
      ])

      File.read!(out)
    after
      File.rm_rf!(dir)
    end
  end

  @doc "A JPEG carrying an EXIF `Orientation` tag."
  @spec oriented_jpeg(1..8) :: binary()
  def oriented_jpeg(orientation) do
    <<0xFF, 0xD8, rest::binary>> = media!(:jpeg)

    ifd =
      <<0x00, 0x01>> <>
        <<0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, orientation::16, 0x00, 0x00>> <>
        <<0x00, 0x00, 0x00, 0x00>>

    exif = "Exif" <> <<0, 0>> <> "MM" <> <<0x00, 0x2A, 0x00, 0x00, 0x00, 0x08>> <> ifd

    <<0xFF, 0xD8>> <> <<0xFF, 0xE1, byte_size(exif) + 2::16>> <> exif <> rest
  end

  @doc "A JPEG whose EXIF carries a GPS block holding the tags given, in the byte order given."
  @spec located_jpeg([{non_neg_integer(), atom(), term()}], :big | :little) :: binary()
  def located_jpeg(gps, endian \\ :big) do
    <<0xFF, 0xD8, rest::binary>> = media!(:jpeg)

    gps_offset = 8 + 2 + 12 + 4
    data_offset = gps_offset + 2 + 12 * length(gps) + 4

    {entries, data} =
      Enum.reduce(gps, {"", ""}, fn {tag, type, value}, {entries, data} ->
        {type_number, count, bytes} = tiff_value(type, value, endian)

        {field, data} =
          if byte_size(bytes) <= 4 do
            {bytes <> :binary.copy(<<0>>, 4 - byte_size(bytes)), data}
          else
            {tiff_int(data_offset + byte_size(data), 32, endian), data <> bytes}
          end

        entry =
          tiff_int(tag, 16, endian) <>
            tiff_int(type_number, 16, endian) <> tiff_int(count, 32, endian) <> field

        {entries <> entry, data}
      end)

    order = if endian == :big, do: "MM" <> <<0x00, 0x2A>>, else: "II" <> <<0x2A, 0x00>>

    tiff =
      order <>
        tiff_int(8, 32, endian) <>
        tiff_int(1, 16, endian) <>
        tiff_int(0x8825, 16, endian) <>
        tiff_int(4, 16, endian) <>
        tiff_int(1, 32, endian) <>
        tiff_int(gps_offset, 32, endian) <>
        tiff_int(0, 32, endian) <>
        tiff_int(length(gps), 16, endian) <> entries <> tiff_int(0, 32, endian) <> data

    exif = "Exif" <> <<0, 0>> <> tiff

    <<0xFF, 0xD8>> <> <<0xFF, 0xE1, byte_size(exif) + 2::16>> <> exif <> rest
  end

  defp tiff_value(:ascii, string, _endian), do: {2, byte_size(string) + 1, string <> <<0>>}
  defp tiff_value(:short, value, endian), do: {3, 1, tiff_int(value, 16, endian)}
  defp tiff_value(:long, value, endian), do: {4, 1, tiff_int(value, 32, endian)}

  defp tiff_value(:rational, pairs, endian) do
    {5, length(pairs),
     Enum.map_join(pairs, fn {numerator, denominator} ->
       tiff_int(numerator, 32, endian) <> tiff_int(denominator, 32, endian)
     end)}
  end

  defp tiff_int(value, bits, :big), do: <<value::big-size(bits)>>
  defp tiff_int(value, bits, :little), do: <<value::little-size(bits)>>

  @doc "A cartridge dump in the iNES container, one program bank and one character bank."
  @spec rom() :: binary()
  def rom do
    header = "NES\x1a" <> <<1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0>>

    header <> :binary.copy(<<0>>, 16_384) <> :binary.copy(<<0>>, 8_192)
  end
end
