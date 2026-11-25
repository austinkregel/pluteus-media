defmodule Pluteus.Corpus.Filmography do
  @moduledoc """
  What the household's copy of IMDb holds for a title (spec-05 §9.2): the type the
  publisher gives it, and the episodes it numbers within a series.

  A title nothing in the copy holds is answered with nothing (§5.2).
  """

  alias Pluteus.Corpus.Repo

  @doc """
  The type the publisher gives a title — `tvSeries`, `tvEpisode`, `movie` — or nil where
  the copy holds no such title.
  """
  @spec type_of(String.t()) :: String.t() | nil
  def type_of(tconst) do
    case Repo.query!("SELECT title_type FROM imdb.title WHERE tconst = $1", [tconst]) do
      %{rows: []} -> nil
      %{rows: [[type]]} -> type
    end
  end

  @doc """
  The episodes the publisher numbers at `season` and `episode` within `series`, by
  identifier. Ordered, so the answer recorded for one snapshot reads the same each time
  it is asked.
  """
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
