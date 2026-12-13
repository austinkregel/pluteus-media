defmodule Pluteus.Ingest.WaveHeaderTest do
  @moduledoc """
  The length a WAV file's header states ([RIFF], spec-04 §5.4).
  """

  use ExUnit.Case, async: true

  import Pluteus.IngestFixtures, only: [media!: 2]

  alias Pluteus.Ingest.WaveHeader

  # One channel of 16-bit samples at 8 kHz: 16,000 bytes a second.
  @format <<"fmt ", 16::32-little, 1::16-little, 1::16-little, 8_000::32-little,
            16_000::32-little, 2::16-little, 16::16-little>>

  defp wave(chunks), do: <<"RIFF", 0::32-little, "WAVE">> <> chunks

  test "the length is the size of the sound over the bytes a second of it takes" do
    assert WaveHeader.stated_ms(wave(@format <> <<"data", 40_000::32-little>>)) == 2_500
  end

  test "a file ffmpeg wrote states its length in its first bytes, however few follow" do
    bytes = media!(:wav, duration: 3)

    assert WaveHeader.stated_ms(bytes) == 3_000
    assert bytes |> binary_part(0, 4_096) |> WaveHeader.stated_ms() == 3_000
  end

  test "a chunk before the sound is passed over, with the padding an odd length has" do
    odd = <<"LIST", 3::32-little, "abc", 0>>

    assert WaveHeader.stated_ms(wave(odd <> @format <> odd <> <<"data", 16_000::32-little>>)) ==
             1_000
  end

  test "a size the writer never filled in states nothing" do
    for size <- [0, 0xFFFFFFFF] do
      assert WaveHeader.stated_ms(wave(@format <> <<"data", size::32-little>>)) == nil
    end
  end

  test "bytes that end before the sound, or are not a WAV's, state nothing" do
    assert WaveHeader.stated_ms(wave(@format)) == nil
    assert WaveHeader.stated_ms(wave(binary_part(@format, 0, 12))) == nil
    assert WaveHeader.stated_ms(wave(<<"data", 16_000::32-little>>)) == nil
    assert WaveHeader.stated_ms("ID3") == nil
    assert WaveHeader.stated_ms("") == nil
  end
end
