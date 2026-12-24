defmodule Pluteus.ImdbFixtures do
  @moduledoc "Small IMDb datasets in the publisher's gzipped, tab-separated layout."

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Imdb
  alias Pluteus.Corpus.Snapshot

  @corpus "imdb"

  @titles_header "tconst\ttitleType\tprimaryTitle\toriginalTitle\tisAdult\tstartYear\tendYear\truntimeMinutes\tgenres"
  @episodes_header "tconst\tparentTconst\tseasonNumber\tepisodeNumber"

  @doc "title.basics rows, one per `{tconst, type}`."
  @spec titles([{String.t(), String.t()}]) :: binary()
  def titles(rows) do
    lines =
      for {tconst, type} <- rows,
          do: "#{tconst}\t#{type}\tA title\tA title\t0\t1997\t\\N\t30\tComedy"

    Enum.join([@titles_header | lines], "\n") <> "\n"
  end

  @doc "title.episode rows, one per `{tconst, series, season, episode}`."
  @spec episodes([{String.t(), String.t(), integer() | nil, integer() | nil}]) :: binary()
  def episodes(rows) do
    lines =
      for {tconst, series, season, episode} <- rows,
          do: "#{tconst}\t#{series}\t#{number(season)}\t#{number(episode)}"

    Enum.join([@episodes_header | lines], "\n") <> "\n"
  end

  defp number(nil), do: "\\N"
  defp number(number), do: Integer.to_string(number)

  @doc "A verified snapshot dated `stated_on`, with its datasets placed gzipped."
  @spec verified(binary(), binary(), Date.t()) :: Snapshot.t()
  def verified(titles, episodes, stated_on) do
    directory = Corpus.snapshot_directory(@corpus, stated_on)
    File.mkdir_p!(directory)
    File.write!(Path.join(directory, "title.basics.tsv.gz"), :zlib.gzip(titles))
    File.write!(Path.join(directory, "title.episode.tsv.gz"), :zlib.gzip(episodes))

    @corpus
    |> Corpus.begin(stated_on)
    |> Corpus.verified(%{"title.basics.tsv.gz" => %{}, "title.episode.tsv.gz" => %{}})
  end

  @doc "The IMDb snapshot in use, imported from the datasets."
  @spec held!(binary(), binary(), Date.t()) :: Snapshot.t()
  def held!(titles, episodes, stated_on \\ ~D[2026-11-24]) do
    titles |> verified(episodes, stated_on) |> import_whole()
  end

  @doc "Takes every step of importing a verified snapshot."
  @spec import_whole(Snapshot.t()) :: Snapshot.t()
  def import_whole(%Snapshot{} = snapshot) do
    case Imdb.import_snapshot(snapshot) do
      {:continuing, _step} -> import_whole(snapshot)
      %Snapshot{} = finished -> finished
    end
  end
end
