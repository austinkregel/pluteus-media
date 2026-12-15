defmodule Pluteus.Ingest.Plexmatch do
  @moduledoc """
  A match file that names a show and says which of its episodes each file is.

  The format is a media manager's, like a cue sheet, and `Pluteus.Ingest.Cue` is its
  sibling here: lines of `Field: value`, where one field repeats and carries a member.

      Title: King of the Hill
      Year: 1997
      TvdbId: 73903
      Episode: S14E01: Season 14/King of the Hill - S14E01 - Return of the King.mkv

  An `Episode` line names a file **by path relative to the directory the match file sits
  in**, so one document at the top of a show covers every season under it. Its season and
  episode are the ones the line states, and a line stating a season and no episode states
  only the season.

      Episode: SP07: Specials/Overlord - S00E07.mkv
      Episode: S03E18-E19-E20-E21: Season 3/Sozin's Comet.mkv

  `SP` numbers a special, which is an episode of season 0. A line numbering several
  episodes names one file holding all of them, and states the first of them as its
  episode.

  A line that is not of this shape is not a member. A file the document does not name is
  one the document says nothing about.
  """

  @typedoc """
  What a match file states: its own fields, and the member each `Episode` line names.
  """
  @type t :: %{
          fields: %{String.t() => String.t()},
          members: [
            %{
              season: non_neg_integer(),
              episode: pos_integer() | nil,
              path: String.t()
            }
          ]
        }

  @doc """
  Reads a match file.

  A file with none of this shape reads as no fields and no members.
  """
  @spec read(binary()) :: t()
  def read(bytes) when is_binary(bytes) do
    stated =
      bytes
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)
      |> Enum.map(&stated/1)
      |> Enum.reject(&is_nil/1)

    %{fields: fields(stated), members: for({:member, member} <- stated, do: member)}
  end

  defp fields(stated) do
    Enum.reduce(stated, %{}, fn
      {:field, {name, value}}, carried -> Map.put_new(carried, name, value)
      {:member, _member}, carried -> carried
    end)
  end

  @doc """
  Which member of a match file names the given path, or nil.

  The path is relative to the match file's own directory.
  """
  @spec member_at(t(), String.t()) :: map() | nil
  def member_at(%{members: members}, path) do
    Enum.find(members, &(String.downcase(&1.path) == String.downcase(path)))
  end

  defp stated(""), do: nil

  defp stated(line) do
    case String.split(line, ":", parts: 2) do
      [name, rest] -> named(String.downcase(String.trim(name)), String.trim(rest))
      _not_a_field -> nil
    end
  end

  # An episode line carries a member: `S14E01: <path>`.
  defp named("episode", rest), do: member(rest)
  defp named("", _rest), do: nil
  defp named(name, value), do: {:field, {name, value}}

  defp member(rest) do
    with [marker, path] <- String.split(rest, ":", parts: 2),
         %{"season" => season} = taken <- numbered(String.trim(marker)) do
      {:member,
       %{
         season: String.to_integer(season),
         episode: numeral(taken["episode"]),
         path: String.trim(path)
       }}
    else
      _not_a_member -> nil
    end
  end

  defp numbered(marker) do
    case Regex.named_captures(~r/^sp(?<episode>\d+)$/i, marker) do
      nil -> Regex.named_captures(~r/^s(?<season>\d+)(e(?<episode>\d+)(-e\d+)*)?$/i, marker)
      special -> Map.put(special, "season", "0")
    end
  end

  # A line stating a season and no episode states only the season. An empty episode
  # capture is read as nil.
  defp numeral(""), do: nil
  defp numeral(digits), do: String.to_integer(digits)
end
