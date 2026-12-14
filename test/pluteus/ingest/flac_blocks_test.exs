defmodule Pluteus.Ingest.FlacBlocksTest do
  @moduledoc """
  Where a FLAC file's sound is, when its header leads somewhere else ([RFC9639],
  spec-04 §5.4).
  """

  use ExUnit.Case, async: true

  import Pluteus.IngestFixtures, only: [media!: 2]

  alias Pluteus.Ingest.FlacBlocks

  @wrap 0x1000000
  @stream_info <<0::1, 0::7, 34::24, 0::272>>
  @frame <<0xFF, 0xF8, 0x53, 0x1C>>

  test "a file ffmpeg wrote has its sound where its blocks end" do
    assert FlacBlocks.sound_beyond(file!([{0, media!(:flac, duration: 1)}])) == nil
  end

  test "padding too long to state its length leaves the sound a multiple of 16 MiB further" do
    head = "fLaC" <> @stream_info <> <<1::1, 1::7, 100::24>>
    stated = byte_size(head) + 100

    for wraps <- 1..2 do
      sound = stated + wraps * @wrap
      assert FlacBlocks.sound_beyond(file!([{0, head}, {sound, @frame}])) == sound
    end
  end

  test "no sound at such a distance is none found" do
    head = "fLaC" <> @stream_info <> <<1::1, 1::7, 100::24>>

    assert FlacBlocks.sound_beyond(file!([{0, head}])) == nil
    assert FlacBlocks.sound_beyond(file!([{0, head}, {@wrap * 2, @frame}])) == nil
  end

  test "a chain that leads into zeros, ends early or is not a FLAC's answers nothing" do
    into_zeros = "fLaC" <> @stream_info <> <<0::1, 1::7, 100::24>>

    assert FlacBlocks.sound_beyond(file!([{0, into_zeros}, {@wrap, @frame}])) == nil
    assert FlacBlocks.sound_beyond(file!([{0, "fLaC" <> @stream_info}])) == nil
    assert FlacBlocks.sound_beyond(file!([{0, "fLaC"}])) == nil
    assert FlacBlocks.sound_beyond(file!([{0, "ID3"}])) == nil
    assert FlacBlocks.sound_beyond(file!([{0, ""}])) == nil
  end

  # A file of these bytes at these offsets, and zeros between them.
  defp file!(written) do
    path = Path.join(System.tmp_dir!(), "blocks-#{System.unique_integer([:positive])}.flac")
    on_exit(fn -> File.rm!(path) end)

    File.open!(path, [:write, :raw, :binary], fn device ->
      for {offset, bytes} <- written, do: :ok = :file.pwrite(device, offset, bytes)
    end)

    path
  end
end
