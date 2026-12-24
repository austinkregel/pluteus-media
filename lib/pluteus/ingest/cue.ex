defmodule Pluteus.Ingest.Cue do
  @moduledoc "Reads a cue sheet: its files, the release's title and performer, and where each track starts."

  @frames_per_second 75

  @type track :: %{
          number: pos_integer(),
          title: String.t() | nil,
          start_ms: non_neg_integer(),
          start_frames: non_neg_integer(),
          file: String.t() | nil,
          type: String.t() | nil,
          pregap_frames: non_neg_integer()
        }
  @type t :: %{
          file: String.t() | nil,
          files: [String.t()],
          title: String.t() | nil,
          performer: String.t() | nil,
          tracks: [track()]
        }

  @doc "The sheet's contents, raising on a track with no INDEX 01."
  @spec parse(binary()) :: t()
  def parse(bytes) do
    bytes
    |> String.replace_prefix(<<0xEF, 0xBB, 0xBF>>, "")
    |> String.normalize(:nfc)
    |> String.split(~r/\r?\n/)
    |> Enum.map(&String.trim/1)
    |> Enum.reduce(
      %{file: nil, files: [], current_file: nil, title: nil, performer: nil, tracks: []},
      &line/2
    )
    |> Map.delete(:current_file)
    |> Map.update!(:files, &Enum.reverse/1)
    |> Map.update!(:tracks, fn tracks -> tracks |> Enum.reverse() |> Enum.map(&started!/1) end)
  end

  defp line("FILE " <> rest, sheet) do
    file = quoted(rest, :token)
    %{sheet | file: sheet.file || file, files: [file | sheet.files], current_file: file}
  end

  defp line("TRACK " <> rest, sheet) do
    [number, type] =
      case String.split(rest) do
        [number, type | _] -> [number, String.upcase(type)]
        [number] -> [number, nil]
      end

    {number, ""} = Integer.parse(number)

    track = %{
      number: number,
      title: nil,
      start_ms: nil,
      start_frames: nil,
      file: nil,
      type: type,
      pregap_frames: 0
    }

    %{sheet | tracks: [track | sheet.tracks]}
  end

  defp line("PREGAP " <> time, %{tracks: [track | earlier]} = sheet),
    do: %{sheet | tracks: [%{track | pregap_frames: frames(time)} | earlier]}

  defp line("TITLE " <> rest, %{tracks: []} = sheet), do: %{sheet | title: quoted(rest, :line)}

  defp line("TITLE " <> rest, %{tracks: [track | earlier]} = sheet),
    do: %{sheet | tracks: [%{track | title: quoted(rest, :line)} | earlier]}

  defp line("PERFORMER " <> rest, %{tracks: []} = sheet),
    do: %{sheet | performer: quoted(rest, :line)}

  defp line("INDEX 01 " <> time, %{tracks: [track | earlier]} = sheet) do
    started = %{
      track
      | start_ms: milliseconds(time),
        start_frames: frames(time),
        file: sheet.current_file
    }

    %{sheet | tracks: [started | earlier]}
  end

  defp line(_other, sheet), do: sheet

  defp started!(%{start_ms: nil, number: number}),
    do: raise(ArgumentError, "cue sheet track #{number} has no INDEX 01")

  defp started!(track), do: track

  defp quoted(rest, extent) do
    case {Regex.run(~r/^"([^"]*)"/, rest), extent} do
      {[_, value], _extent} -> value
      {nil, :token} -> rest |> String.split() |> hd()
      {nil, :line} -> String.trim(rest)
    end
  end

  defp milliseconds(time), do: div(frames(time) * 1000, @frames_per_second)

  defp frames(time) do
    [minutes, seconds, frames] =
      time |> String.trim() |> String.split(":") |> Enum.map(&String.to_integer/1)

    (minutes * 60 + seconds) * @frames_per_second + frames
  end
end
