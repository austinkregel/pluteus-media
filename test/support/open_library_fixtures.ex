defmodule Pluteus.OpenLibraryFixtures do
  @moduledoc """
  Open Library dumps, small and laid out as the publisher lays out its own: gzipped,
  one record per line as `type, key, revision, last_modified, JSON`, tab-separated, the
  JSON being the record.
  """

  alias Pluteus.Corpus
  alias Pluteus.Corpus.OpenLibrary
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Matching.Registry

  @corpus "open_library"

  @doc """
  An edition's dump line. `record` is merged into a record carrying the edition's key and
  type, so a test states only the fields it is about.
  """
  @spec edition(String.t(), map()) :: String.t()
  def edition(key, record \\ %{}),
    do: line("/type/edition", "/books/" <> key, Map.merge(%{"title" => "A book"}, record))

  @doc "A redirect's dump line, from one key to another, each with its own path."
  @spec redirect(String.t(), String.t()) :: String.t()
  def redirect(from, to), do: line("/type/redirect", from, %{"location" => to})

  defp line(type, key, record) do
    record = Map.merge(record, %{"key" => key, "type" => %{"key" => type}})

    Enum.join(
      [type, key, "3", "2026-01-03T18:14:02.834193", Jason.encode!(record)],
      "\t"
    ) <> "\n"
  end

  @doc """
  A snapshot dated `stated_on`, verified, with dumps of `editions` and `redirects` placed
  where its fetch would have left them, under the names the registry gives them.
  """
  @spec verified([String.t()], [String.t()], Date.t()) :: Snapshot.t()
  def verified(editions, redirects, stated_on) do
    directory = Corpus.snapshot_directory(@corpus, stated_on)
    File.mkdir_p!(directory)

    [editions_file, redirects_file] =
      Enum.map(Registry.fetch!(@corpus).files, &Registry.named(&1, stated_on))

    File.write!(Path.join(directory, editions_file), :zlib.gzip(editions))
    File.write!(Path.join(directory, redirects_file), :zlib.gzip(redirects))

    @corpus
    |> Corpus.begin(stated_on)
    |> Corpus.verified(%{editions_file => %{}, redirects_file => %{}})
  end

  @doc """
  Imports `editions` and `redirects` as the Open Library snapshot in use, taking every
  step.
  """
  @spec held!([String.t()], [String.t()], Date.t()) :: Snapshot.t()
  def held!(editions, redirects \\ [], stated_on \\ ~D[2026-10-31]) do
    editions |> verified(redirects, stated_on) |> import_whole()
  end

  @doc "Takes every step of importing a verified snapshot."
  @spec import_whole(Snapshot.t()) :: Snapshot.t()
  def import_whole(%Snapshot{} = snapshot) do
    case OpenLibrary.import_snapshot(snapshot) do
      {:continuing, _step} -> import_whole(snapshot)
      %Snapshot{} = finished -> finished
    end
  end
end
