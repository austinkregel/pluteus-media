defmodule Pluteus.Corpus.Filmography do
  @moduledoc "The type and episode numbering a household's copy of IMDb holds for a title."

  alias Pluteus.Corpus.Repo

  @doc "The publisher's type for a title, or nil where the copy holds no such title."
  @spec type_of(String.t()) :: String.t() | nil
  def type_of(tconst) do
    case Repo.query!("SELECT title_type FROM imdb.title WHERE tconst = $1", [tconst]) do
      %{rows: []} -> nil
      %{rows: [[type]]} -> type
    end
  end

  @doc "The episode identifiers at a season and episode number within a series, ordered."
  @spec episodes(String.t(), non_neg_integer(), non_neg_integer()) :: [String.t()]
  def episodes(series, season, episode) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT tconst FROM imdb.episode
        WHERE parent = $1 AND season = $2 AND episode = $3
        ORDER BY tconst
        """,
        [series, season, episode]
      )

    List.flatten(rows)
  end
end
