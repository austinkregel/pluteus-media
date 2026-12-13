defmodule Pluteus.Ingest.WaveHeader do
  @moduledoc """
  The length a WAV file's own header states ([RIFF], spec-04 §5.4).

  ffprobe answers this for a whole file and not for one cut short: finding fewer bytes
  than the header promises, it sets the promise aside and works a length out from the
  bytes there are, which is the length of what is left.
  """

  # What a writer that could not go back and fill the size in leaves in its place.
  @unfilled [0, 0xFFFFFFFF]

  @doc """
  The stated length in milliseconds, from a file's first bytes.

  Nil where they are not a WAV's, where the sound begins further in than they reach, and
  where the writer never filled the size in.
  """
  @spec stated_ms(binary()) :: non_neg_integer() | nil
  def stated_ms(<<"RIFF", _size::32, "WAVE", chunks::binary>>), do: data_after(chunks, nil)
  def stated_ms(_not_a_wave), do: nil

  # `fmt ` gives the bytes a second of sound takes and comes before `data`, which gives how
  # many there are. A chunk of odd length is followed by a byte of padding.
  defp data_after(<<"data", size::32-little, _sound::binary>>, bytes_a_second)
       when is_integer(bytes_a_second) and bytes_a_second > 0 and size not in @unfilled,
       do: round(size * 1000 / bytes_a_second)

  defp data_after(<<"data", _rest::binary>>, _bytes_a_second), do: nil

  defp data_after(<<"fmt ", size::32-little, body::binary>>, _none_yet) do
    case body do
      <<_format::16, _channels::16, _rate::32, bytes_a_second::32-little, _rest::binary>> ->
        body |> past(size) |> data_after(bytes_a_second)

      _cut_off ->
        nil
    end
  end

  defp data_after(<<_id::binary-4, size::32-little, body::binary>>, bytes_a_second),
    do: body |> past(size) |> data_after(bytes_a_second)

  defp data_after(_no_more, _bytes_a_second), do: nil

  defp past(body, size) do
    padded = size + rem(size, 2)

    if byte_size(body) >= padded,
      do: binary_part(body, padded, byte_size(body) - padded),
      else: <<>>
  end
end
