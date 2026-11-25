defmodule Pluteus.Corpus.Imdb do
  @moduledoc """
  Imports a verified snapshot of IMDb's title and episode datasets into the corpora's
  database (spec-05 §5.7, §9.2), one step at a time.

    1. **Begin.** Staging begins beside `imdb` (`Pluteus.Corpus.Staging`).
    2. **Load.** One table per step, read from its dataset as it streams out of the gzip,
       loaded and indexed in one transaction: `title` from title.basics, `episode` from
       title.episode.
    3. **Exchange.** Once both tables are staged, the staging schema and `imdb` are
       exchanged in the same transaction as the snapshot is marked imported.

  **Each dataset is tab-separated with a header row, and `\\N` for a value the publisher
  leaves out**, as the publisher documents them. That is PostgreSQL's own text format for
  `COPY`, so a row is loaded as the columns it is read to and nothing is rewritten. A
  header that is not the documented one, a title identifier that is not `tt` and at
  least seven digits, a season or an episode number that is neither a number nor left
  out, or a title with no type, is a dataset that is not what it claims to be, and the
  step raises.

  Of title.basics only the identifier and the type are held: the type is what says
  whether an identifier is a series' or a work's (§4.1), and nothing reads a title's
  names, years or genres.

  Once imported, the snapshot's downloaded files are removed.
  """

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

  # The tables in the order they are loaded, the dataset each is read from, and what a
  # lookup needs of it.
  @tables [
    {"title", @titles, ["ADD PRIMARY KEY (tconst)"]},
    {"episode", @episodes, ["ADD PRIMARY KEY (tconst)", {:index, "parent, season, episode"}]}
  ]

  # Rows sent to the database per message: enough that a message's cost is its rows.
  @chunk 10_000

  @typedoc "The step a run took, where the import is not yet whole."
  @type step :: :begun | {:loaded, String.t()}

  @doc """
  Takes the next step of importing a verified snapshot: answers the step taken, or the
  snapshot imported once the last step is taken.
  """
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

  # A title is held as its identifier and its type, which are its first two columns.
  defp row("title", line) do
    [tconst, type, _rest] = String.split(line, "\t", parts: 3)
    identifier!(tconst, line)
    if type in ["", "\\N"], do: raise("#{inspect(line)} names no type")
    [tconst, ?\t, type, ?\n]
  end

  # An episode is held as the publisher wrote it, once each column is what it says.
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
