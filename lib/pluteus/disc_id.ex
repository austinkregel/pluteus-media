defmodule Pluteus.DiscId do
  @moduledoc "A disc's table of contents, and the MusicBrainz disc ID it hashes to."

  @sectors_before_the_first_track 150
  @samples_per_sector 588

  @typedoc "A table of contents: the first and last track, the lead-out, and each offset."
  @type toc :: %{
          first: pos_integer(),
          last: pos_integer(),
          leadout: pos_integer(),
          offsets: [pos_integer()]
        }

  @typedoc "Why a sheet and its file yield no table of contents."
  @type not_computable ::
          :data_track_first
          | :data_track_between_audio
          | :data_track_in_audio_file
          | :several_files
          | :track_type_not_stated
          | :first_track_not_one
          | {:not_whole_sectors, pos_integer()}
          | :malformed

  @doc "The disc ID a table of contents hashes to."
  @spec id(toc()) :: String.t()
  def id(%{first: first, last: last, leadout: leadout, offsets: offsets}) do
    slots = offsets ++ List.duplicate(0, 99 - length(offsets))

    hex =
      IO.iodata_to_binary([
        hex(first, 2),
        hex(last, 2),
        hex(leadout, 8),
        Enum.map(slots, &hex(&1, 8))
      ])

    :sha
    |> :crypto.hash(hex)
    |> Base.encode64()
    |> String.replace(["+", "/", "="], fn
      "+" -> "."
      "/" -> "_"
      "=" -> "-"
    end)
  end

  defp hex(value, width),
    do: value |> Integer.to_string(16) |> String.pad_leading(width, "0")

  @doc "The table of contents a cue sheet's tracks and their file make, where the sheet says enough."
  @spec toc([Pluteus.Ingest.Cue.track()], non_neg_integer()) ::
          {:ok, toc()} | {:error, not_computable()}
  def toc(tracks, samples) do
    tracks = Enum.sort_by(tracks, & &1.number)
    {audio, after_audio} = Enum.split_while(tracks, &(&1.type == "AUDIO"))

    with :ok <- typed(tracks),
         :ok <- audio_first(audio),
         :ok <- only_data_after(after_audio),
         {:ok, file} <- one_file(audio),
         :ok <- data_elsewhere(after_audio, file),
         :ok <- first_is_one(audio),
         {:ok, sectors} <- whole_sectors(samples) do
      offsets = offsets(audio)
      leadout = @sectors_before_the_first_track + sectors + pregaps(audio)

      checked(%{first: 1, last: List.last(audio).number, leadout: leadout, offsets: offsets})
    end
  end

  defp typed(tracks) do
    if Enum.any?(tracks, &is_nil(&1.type)), do: {:error, :track_type_not_stated}, else: :ok
  end

  defp audio_first([]), do: {:error, :data_track_first}
  defp audio_first(_audio), do: :ok

  defp only_data_after(after_audio) do
    if Enum.any?(after_audio, &(&1.type == "AUDIO")),
      do: {:error, :data_track_between_audio},
      else: :ok
  end

  defp one_file(audio) do
    case audio |> Enum.map(& &1.file) |> Enum.uniq() do
      [file] -> {:ok, file}
      _several -> {:error, :several_files}
    end
  end

  defp data_elsewhere(after_audio, file) do
    if Enum.any?(after_audio, &(&1.file == file)),
      do: {:error, :data_track_in_audio_file},
      else: :ok
  end

  defp first_is_one([%{number: 1} | _rest]), do: :ok
  defp first_is_one(_audio), do: {:error, :first_track_not_one}

  defp whole_sectors(samples) do
    case rem(samples, @samples_per_sector) do
      0 -> {:ok, div(samples, @samples_per_sector)}
      remainder -> {:error, {:not_whole_sectors, remainder}}
    end
  end

  defp offsets(audio) do
    {offsets, _pregaps} =
      Enum.map_reduce(audio, 0, fn track, pregaps ->
        pregaps = pregaps + track.pregap_frames
        {@sectors_before_the_first_track + track.start_frames + pregaps, pregaps}
      end)

    offsets
  end

  defp pregaps(audio), do: audio |> Enum.map(& &1.pregap_frames) |> Enum.sum()

  defp checked(%{last: last, leadout: leadout, offsets: offsets} = toc) do
    rising = offsets |> Enum.chunk_every(2, 1, :discard) |> Enum.all?(fn [a, b] -> a < b end)

    if rising and leadout > List.last(offsets) and last == length(offsets) and last <= 99,
      do: {:ok, toc},
      else: {:error, :malformed}
  end
end
