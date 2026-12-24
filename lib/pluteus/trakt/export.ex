defmodule Pluteus.Trakt.Export do
  @moduledoc "The plays, paused titles and ratings in a directory exported from Trakt."

  @typedoc "What Trakt says a play, a pause or a rating is of."
  @type subject :: %{
          type: :episode | :film | :series | :season,
          title: String.t(),
          series: String.t() | nil,
          imdb: String.t() | nil,
          season: non_neg_integer() | nil,
          number: non_neg_integer() | nil
        }

  @type t :: %{
          plays: [%{subject: subject(), at: DateTime.t()}],
          paused: [%{subject: subject(), at: DateTime.t(), percent: number()}],
          ratings: [%{subject: subject(), rating: 1..10}]
        }

  @doc "Reads an export, raising where a file or a page of the history is missing."
  @spec read!(Path.t()) :: t()
  def read!(directory) do
    %{
      plays:
        for(
          entry <- history!(directory),
          do: %{subject: subject(entry), at: at!(entry, "watched_at")}
        ),
      paused:
        for(
          entry <- entries!(directory, "watched-playback.json"),
          do: %{
            subject: subject(entry),
            at: at!(entry, "paused_at"),
            percent: Map.fetch!(entry, "progress")
          }
        ),
      ratings:
        for(
          kind <- ~w(shows seasons movies episodes),
          entry <- entries!(directory, "ratings-#{kind}.json"),
          do: %{subject: subject(entry), rating: Map.fetch!(entry, "rating")}
        )
    }
  end

  defp history!(directory) do
    pages =
      for name <- File.ls!(directory),
          [_whole, page] <- [Regex.run(~r/\Awatched-history-(\d+)\.json\z/, name)],
          do: String.to_integer(page)

    if pages == [], do: raise(ArgumentError, "#{directory} holds no watched-history page")

    Enum.flat_map(1..Enum.max(pages), &entries!(directory, "watched-history-#{&1}.json"))
  end

  defp entries!(directory, name),
    do: directory |> Path.join(name) |> File.read!() |> Jason.decode!()

  defp at!(entry, field) do
    {:ok, at, 0} = entry |> Map.fetch!(field) |> DateTime.from_iso8601()
    at
  end

  defp subject(%{"type" => "episode", "episode" => episode, "show" => show}) do
    %{
      type: :episode,
      title: show["title"],
      series: show["ids"]["imdb"],
      imdb: episode["ids"]["imdb"],
      season: Map.fetch!(episode, "season"),
      number: Map.fetch!(episode, "number")
    }
  end

  defp subject(%{"type" => "season", "season" => season, "show" => show}) do
    %{
      type: :season,
      title: show["title"],
      series: show["ids"]["imdb"],
      imdb: nil,
      season: Map.fetch!(season, "number"),
      number: nil
    }
  end

  defp subject(%{"type" => "show", "show" => show}) do
    %{
      type: :series,
      title: show["title"],
      series: show["ids"]["imdb"],
      imdb: nil,
      season: nil,
      number: nil
    }
  end

  defp subject(%{"type" => "movie", "movie" => movie}) do
    %{
      type: :film,
      title: movie["title"],
      series: nil,
      imdb: movie["ids"]["imdb"],
      season: nil,
      number: nil
    }
  end
end
