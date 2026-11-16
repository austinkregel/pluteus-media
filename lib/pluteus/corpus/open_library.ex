defmodule Pluteus.Corpus.OpenLibrary do
  @moduledoc """
  Imports a verified snapshot of Open Library's editions and redirects dumps into the
  corpora's database (spec-05 §5.7, §9.3), one step at a time.

  The editions dump is tens of millions of records, gzipped, more than one job may spend
  in one run, so the import is a sequence of steps each run by a job of its own, and each
  step leaves on disk or in the database the evidence that it is done:

    1. **Extract.** The editions that state an ISBN are taken out of the dump in one pass;
       an edition stating none answers no key a holding carries. Staging begins beside
       `open_library` (`Pluteus.Corpus.Staging`).
    2. **Transform.** Each extracted edition's record is read, and its ISBNs and works are
       written out as the rows of `edition_isbn` and `edition_work`; the redirects dump's
       editions and works as the rows of `redirect`. The records are read in parallel.
    3. **Load.** One table per step, loaded and indexed in one transaction.
    4. **Exchange.** Once every table is staged, the staging schema and `open_library` are
       exchanged in the same transaction as the snapshot is marked imported.

  **Every dump row is `type, key, revision, last_modified, JSON`**, tab-separated, as the
  publisher documents it, and the JSON is the record. A work's key is `OL…W`. An
  edition's is `OL…M`, or, for a few records the publisher made in 2013 from Internet
  Archive items, `ia:` and the item's identifier — three in the October 2026 dump. A key
  of neither form is a dump that is not what it claims to be, and the step raises.

  An ISBN an edition states that does not check is not held: what is answered is the
  edition a holding's checked ISBN names, and an ISBN that does not check names none.

  Once imported, the snapshot's downloaded and extracted files are removed.
  """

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

  # The tables in the order they are loaded, and what a lookup needs of each.
  @tables [
    {"edition_isbn", [{:index, "isbn"}]},
    {"edition_work", [{:index, "edition"}]},
    {"redirect", ["ADD PRIMARY KEY (key)"]}
  ]

  # Records read per task: enough that a task's cost is its records rather than its
  # scheduling, few enough that every core has work until the end.
  @chunk 5_000

  @typedoc "The step a run took, where the import is not yet whole."
  @type step :: :extracted | :transformed | {:loaded, String.t()}

  @doc """
  Takes the next step of importing a verified snapshot: answers the step taken, or the
  snapshot imported once the last step is taken.
  """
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

    # gzip reads the stream and grep keeps the records naming an ISBN field. grep answers
    # 1 where it kept nothing, which is an outcome and not a failure; pipefail makes
    # gzip's own failure the pipeline's.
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

  # Each chunk of records read on a core of its own; the rows come back to be written by
  # the one process holding the files.
  #
  # A record that cannot be read raises in its task, and the exception is carried back and
  # raised again here, in the import's own process: a task's crash would otherwise reach
  # the import as an exit, which the job's isolation does not record as a finding against
  # the corpus the way it records every other failure of an import.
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

  # The redirects dump redirects authors and lists as well as editions and works; only an
  # edition's or a work's is read. Its key and its location are each held as the key they
  # name, and as the publisher wrote them where they name none (`held_as/3`).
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

  # A redirect's key and location name a key of its own kind, with its path as the
  # publisher writes it nearly always, or bare: 4,695 of the October 2026 dump's 1,276,625
  # edition and work redirects write the location bare, every one of them of its own kind.
  # Three name no key at all and are held as written, in COPY's text escaping: two
  # locations, an author and a line of free text, and one key written with a trailing
  # slash beside the record for the same work without one. A lookup following a location
  # that names no key raises naming what it found, and nothing looks up a key no
  # identifier names; the import does not refuse a corpus over records nothing can reach.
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

  # An Internet Archive identifier is letters, digits, underscores, hyphens and periods.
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
