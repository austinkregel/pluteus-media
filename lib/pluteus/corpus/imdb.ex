defmodule Pluteus.Corpus.Imdb do
  @moduledoc "Imports a verified IMDb title and episode snapshot into the corpora's database."

  alias Ecto.Adapters.SQL
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Corpus.Staging

  @corpus "imdb"
  @schema "imdb"

  @titles "title.basics.tsv.gz"
  @episodes "title.episode.tsv.gz"

  @titles_header "tconst\ttitleType\tprimaryTitle\toriginalTitle\tisAdult\tstartYear\tendYear\truntimeMinutes\tgenres"
  @episodes_header "tconst\tparentTconst\tseasonNumber\tepisodeNumber"

  @tables [
    {"title", @titles, ["ADD PRIMARY KEY (tconst)"]},
    {"episode", @episodes, ["ADD PRIMARY KEY (tconst)", {:index, "parent, season, episode"}]}
  ]

  @chunk 10_000

  @typedoc "The step a run took, where the import is not yet whole."
  @type step :: :begun | {:loaded, String.t()}

  @doc "Takes the next import step, or imports the snapshot once every step is taken."
  @spec import_snapshot(Snapshot.t()) :: {:continuing, step()} | Snapshot.t()
  def import_snapshot(%Snapshot{corpus: @corpus, state: :verified} = snapshot) do
    directory = Corpus.snapshot_directory(@corpus, snapshot.stated_on)

    if Staging.begun?(@schema, snapshot) do
      load_or_exchange(snapshot, directory)
    else
      Staging.begin(@schema, snapshot)
      {:continuing, :begun}
    end
  end

  defp load_or_exchange(snapshot, directory) do
    staged = Staging.staged(@schema, snapshot)

    case Enum.reject(@tables, fn {table, _file, _indexes} -> table in staged end) do
      [{table, file, indexes} | _rest] ->
        path = Path.join(directory, file)
        Staging.load(@schema, table, &copy(&1, path, table), indexes)
        {:continuing, {:loaded, table}}

      [] ->
        imported = Staging.exchange(@schema, snapshot)
        File.rm_rf!(directory)
        imported
    end
  end

  defp copy(staged, path, table) do
    lines = File.stream!(path, :line, [:compressed])
    [header] = lines |> Stream.take(1) |> Enum.to_list()
    header!(table, String.trim_trailing(header, "\n"), path)

    %SQL.Stream{} =
      lines
      |> Stream.drop(1)
      |> Stream.map(&row(table, &1))
      |> Stream.chunk_every(@chunk)
      |> Enum.into(SQL.stream(Repo, "COPY #{staged} FROM STDIN"))
  end

  defp header!("title", @titles_header, _path), do: :ok
  defp header!("episode", @episodes_header, _path), do: :ok

  defp header!(_table, header, path),
    do: raise("#{path} begins #{inspect(header)}, which is not the publisher's header")

  defp row("title", line) do
    [tconst, type, _rest] = String.split(line, "\t", parts: 3)
    identifier!(tconst, line)
    if type in ["", "\\N"], do: raise("#{inspect(line)} names no type")
    [tconst, ?\t, type, ?\n]
  end

  defp row("episode", line) do
    case String.split(String.trim_trailing(line, "\n"), "\t") do
      [tconst, parent, season, episode] ->
        identifier!(tconst, line)
        identifier!(parent, line)
        numbered!(season, line)
        numbered!(episode, line)
        line

      _not_four_columns ->
        raise "#{inspect(line)} is not an episode's four columns"
    end
  end

  defp identifier!(value, line) do
    if not (value =~ ~r/\Att[0-9]{7,}\z/),
      do: raise("#{inspect(value)} in #{inspect(line)} is not a title identifier")
  end

  defp numbered!("\\N", _line), do: :ok

  defp numbered!(value, line) do
    if not (value =~ ~r/\A[0-9]+\z/),
      do: raise("#{inspect(value)} in #{inspect(line)} is neither a number nor left out")
  end
end
