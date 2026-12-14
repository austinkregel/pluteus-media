defmodule Pluteus.Ingest.ProbeTest do
  @moduledoc """
  What ffprobe reads of a file, and what it says about one, are two answers (spec-04 §5.1).
  """

  use ExUnit.Case, async: true

  import Bitwise
  import ExUnit.CaptureLog
  import Pluteus.IngestFixtures, only: [media!: 2, undecodable: 1]

  alias Pluteus.Ingest.Probe

  test "a file ffprobe reads and complains about is read, and the complaint is logged" do
    path = written!(with_unreadable_frame(media!(:mp3, untagged: true)), ".mp3")

    {read, log} = with_log(fn -> Probe.probe_file(path) end)

    assert {:ok, %{"streams" => [%{"codec_name" => "mp3"}], "format" => format}} = read
    assert format["tags"]["album"] == "Album"

    assert log =~ "Cannot read BOM value"
    assert log =~ path
  end

  test "a file ffprobe reads without complaint logs nothing" do
    path = written!(media!(:flac, []), ".flac")

    {read, log} = with_log(fn -> Probe.probe_file(path) end)

    assert {:ok, %{"streams" => [_audio]}} = read

    # A capture holds what every process logs meanwhile, and the probe's line names its file.
    refute log =~ path
  end

  test "a file ffprobe cannot read answers with what ffprobe said, and nothing else" do
    path = written!(undecodable(4_096), ".bin")

    assert {:error, {:ffprobe, 1, said}} = Probe.probe_file(path)
    assert said == "#{path}: Invalid data found when processing input"
  end

  # An ID3 tag whose second frame says it is UTF-16 and holds too few bytes to say which.
  defp with_unreadable_frame(mp3) do
    {:ok, length} = Pluteus.Id3.tag_bytes(mp3)
    audio = binary_part(mp3, length, byte_size(mp3) - length)
    frames = frame("TALB", <<0>> <> "Album") <> frame("TPE4", <<1, 0>>)

    "ID3" <> <<3, 0, 0>> <> synchsafe(byte_size(frames)) <> frames <> audio
  end

  defp frame(id, body), do: id <> <<byte_size(body)::32, 0, 0>> <> body

  defp synchsafe(n),
    do: <<n >>> 21 &&& 0x7F, n >>> 14 &&& 0x7F, n >>> 7 &&& 0x7F, n &&& 0x7F>>

  defp written!(bytes, extension) do
    name = "pluteus-probe-#{System.unique_integer([:positive])}#{extension}"
    path = Path.join(System.tmp_dir!(), name)

    File.write!(path, bytes)
    on_exit(fn -> File.rm!(path) end)
    path
  end
end
