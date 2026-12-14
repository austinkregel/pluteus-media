defmodule Pluteus.Ingest.FlacBlocks do
  @moduledoc """
  Where a FLAC file's sound is, when its own header leads somewhere else ([RFC9639],
  spec-04 §5.4).

  A FLAC opens with a chain of blocks, each stating its length, and its sound follows the
  last. A length has 24 bits, so a block of 16 MiB or more cannot state its own: a tagger
  that writes one anyway leaves a length short by a multiple of 16 MiB. Whatever reads the
  chain then looks for sound inside the block, and ffmpeg finds none and says nothing.
  """

  # What a length that does not fit its 24 bits is short by a multiple of.
  @wrap 0x1000000

  @stream_info 0

  @doc """
  The offset a file's sound begins at, where its blocks end a multiple of 16 MiB before it.

  Nil where the sound is where the blocks say it is, where no sound is found at such a
  distance, and where the file is not a FLAC or its chain of blocks is broken.
  """
  @spec sound_beyond(Path.t()) :: pos_integer() | nil
  def sound_beyond(path) do
    File.open!(path, [:read, :raw, :binary], fn device ->
      with <<"fLaC", last::1, @stream_info::7, length::24>> <- at(device, 0, 8, path),
           stated when is_integer(stated) <- blocks_end(device, 8 + length, last, path) do
        beyond(device, stated, path)
      else
        _not_a_chain_of_blocks -> nil
      end
    end)
  end

  # Only the first block describes the stream. Another of its type is a chain that has led
  # into zeros, four bytes of which read as one.
  defp blocks_end(_device, position, 1, _path), do: position

  defp blocks_end(device, position, 0, path) do
    case at(device, position, 4, path) do
      <<_last::1, @stream_info::7, _length::24>> -> nil
      <<last::1, _type::7, length::24>> -> blocks_end(device, position + 4 + length, last, path)
      _cut_off -> nil
    end
  end

  defp beyond(device, stated, path) do
    found =
      stated
      |> Stream.iterate(&(&1 + @wrap))
      |> Stream.map(&{&1, at(device, &1, 2, path)})
      |> Enum.find(fn {_position, bytes} -> byte_size(bytes) < 2 or frame?(bytes) end)

    case found do
      {^stated, _bytes} -> nil
      {position, <<_frame::binary-2>>} -> position
      {_past_the_end, _bytes} -> nil
    end
  end

  # Every frame of sound opens with the same fifteen bits; the sixteenth says whether its
  # frames are all one size.
  defp frame?(<<0b111111111111100::15, _blocking::1>>), do: true
  defp frame?(_bytes), do: false

  defp at(device, position, count, path) do
    case :file.pread(device, position, count) do
      {:ok, bytes} -> bytes
      :eof -> <<>>
      {:error, reason} -> raise File.Error, reason: reason, action: "read", path: path
    end
  end
end
