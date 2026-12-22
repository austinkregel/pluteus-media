defmodule Pluteus.Corpus.OpenLibrary do
  @moduledoc "Imports a verified Open Library snapshot into the corpora's database."

  alias Ecto.Adapters.SQL
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Corpus.Staging
  alias Pluteus.Isbn
  alias Pluteus.Matching.Registry

  @corpus "open_library"
  @schema "open_library"

  @editions "ol_dump_editions_{stated_on}.txt.gz"
  @redirects "ol_dump_redirects_{stated_on}.txt.gz"

  @tables [
    {"edition_isbn", [{:index, "isbn"}]},
    {"edition_work", [{:index, "edition"}]},
    {"redirect", ["ADD PRIMARY KEY (key)"]}
  ]

  @chunk 5_000

  @typedoc "The step a run took, where the import is not yet whole."
  @type step :: :extracted | :transformed | {:loaded, String.t()}

  @doc "Takes the next import step, or imports the snapshot once every step is taken."
  @spec import_snapshot(Snapshot.t()) :: {:continuing, step()} | Snapshot.t()
  def import_snapshot(%Snapshot{corpus: @corpus, state: :verified} = snapshot) do
    directory = Corpus.snapshot_directory(@corpus, snapshot.stated_on)
    extracted = Path.join(directory, "extracted")
    transformed = Path.join(directory, "transformed")

    cond do
      not File.dir?(extracted) ->
        extract(snapshot, directory, extracted)

      not File.dir?(transformed) ->
        transform(snapshot, directory, extracted, transformed)

      true ->
        load_or_exchange(snapshot, directory, transformed)
    end
  end

  defp extract(snapshot, directory, extracted) do
    extracting = Path.join(directory, "extracting")
    File.rm_rf!(extracting)
    File.mkdir_p!(extracting)

    editions = Path.join(directory, Registry.named(@editions, snapshot.stated_on))
    out = Path.join(extracting, "editions.txt")

    script = ~s(gzip -dc "$1" | { grep -F '"isbn_' || [ "$?" -eq 1 ]; } > "$2")

    case System.cmd("bash", ["-o", "pipefail", "-c", script, "extract", editions, out],
           stderr_to_stdout: true
         ) do
      {_output, 0} -> :ok
      {output, status} -> raise "extracting #{editions} exited #{status}: #{output}"
    end

    File.rename!(extracting, extracted)
    Staging.begin(@schema, snapshot)
    {:continuing, :extracted}
  end

  defp transform(snapshot, directory, extracted, transformed) do
    transforming = Path.join(directory, "transforming")
    File.rm_rf!(transforming)
    File.mkdir_p!(transforming)

    isbns = File.open!(Path.join(transforming, "edition_isbn"), [:write, :binary])
    works = File.open!(Path.join(transforming, "edition_work"), [:write, :binary])

    try do
      extracted
      |> Path.join("editions.txt")
      |> File.stream!(:line)
      |> in_parallel(fn chunk -> chunk |> Enum.map(&edition_rows/1) |> Enum.unzip() end)
      |> Enum.each(fn {isbn_rows, work_rows} ->
        :ok = IO.binwrite(isbns, isbn_rows)
        :ok = IO.binwrite(works, work_rows)
      end)
    after
      :ok = File.close(isbns)
      :ok = File.close(works)
    end

    redirects = Path.join(directory, Registry.named(@redirects, snapshot.stated_on))

    File.open!(Path.join(transforming, "redirect"), [:write, :binary], fn redirect ->
      redirects
      |> File.stream!(:line, [:compressed])
      |> in_parallel(&Enum.map(&1, fn line -> redirect_rows(line) end))
      |> Enum.each(&(:ok = IO.binwrite(redirect, &1)))
    end)

    File.rename!(transforming, transformed)
    {:continuing, :transformed}
  end

  defp in_parallel(lines, read_chunk) do
    lines
    |> Stream.chunk_every(@chunk)
    |> Task.async_stream(
      fn chunk ->
        try do
          {:read, read_chunk.(chunk)}
        rescue
          exception -> {:raised, exception, __STACKTRACE__}
        end
      end,
      max_concurrency: System.schedulers_online(),
      ordered: false,
      timeout: :infinity
    )
    |> Stream.map(fn
      {:ok, {:read, rows}} -> rows
      {:ok, {:raised, exception, stacktrace}} -> reraise exception, stacktrace
    end)
  end

  defp edition_rows(line) do
    {key, record} = record(line)
    edition = key!(key, "/books/", "M")

    isbns =
      for value <- Map.get(record, "isbn_13", []) ++ Map.get(record, "isbn_10", []),
          {:ok, isbn} <- [Isbn.form(value)],
          uniq: true,
          do: [isbn, ?\t, edition, ?\n]

    works =
      for %{"key" => work} <- Map.get(record, "works", []),
          uniq: true,
          do: [edition, ?\t, key!(work, "/works/", "W"), ?\n]

    {isbns, works}
  end

  defp redirect_rows(line) do
    case record(line) do
      {"/books/" <> _ = key, record} ->
        [held_as(key, "/books/", "M"), ?\t, held_as(record["location"], "/books/", "M"), ?\n]

      {"/works/" <> _ = key, record} ->
        [held_as(key, "/works/", "W"), ?\t, held_as(record["location"], "/works/", "W"), ?\n]

      {_another_kind, _record} ->
        []
    end
  end

  defp held_as(location, prefix, kind) do
    bare = String.replace_prefix(location, prefix, "")

    if bare =~ ~r/\AOL[0-9]+#{kind}\z/ or item_key?(bare, kind),
      do: bare,
      else: escaped(location)
  end

  defp escaped(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("\t", "\\t")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end

  defp record(line) do
    [_type, key, _revision, _last_modified, json] = String.split(line, "\t", parts: 5)
    {key, Jason.decode!(json)}
  end

  defp key!(path, prefix, kind) do
    with ^prefix <> identifier <- path,
         true <- identifier =~ ~r/\AOL[0-9]+#{kind}\z/ or item_key?(identifier, kind) do
      identifier
    else
      _not_the_publisher_s -> raise "#{inspect(path)} is not a #{prefix}OL…#{kind} key"
    end
  end

  defp item_key?(identifier, "M"), do: identifier =~ ~r/\Aia:[A-Za-z0-9_.-]+\z/
  defp item_key?(_identifier, "W"), do: false

  defp load_or_exchange(snapshot, directory, transformed) do
    staged = Staging.staged(@schema, snapshot)

    case Enum.reject(@tables, fn {table, _indexes} -> table in staged end) do
      [{table, indexes} | _rest] ->
        path = Path.join(transformed, table)
        Staging.load(@schema, table, &copy(&1, path), indexes)
        {:continuing, {:loaded, table}}

      [] ->
        imported = Staging.exchange(@schema, snapshot)
        File.rm_rf!(directory)
        imported
    end
  end

  defp copy(staged, path) do
    rows = File.stream!(path, 1_048_576)
    %SQL.Stream{} = Enum.into(rows, SQL.stream(Repo, "COPY #{staged} FROM STDIN"))
  end
end
