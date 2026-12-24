defmodule Pluteus.Ingest.Plexmatch do
  @moduledoc "A match file that names a show and says which of its episodes each file is."

  @typedoc "What a match file states."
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

  @doc "Reads a match file, which may carry no fields and no members."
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

  @doc "Which member of a match file names the given path, or nil."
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

  defp numeral(""), do: nil
  defp numeral(digits), do: String.to_integer(digits)
end
