defmodule Pluteus.Corpus.Staging do
  @moduledoc """
  How a corpus too large to import in one job's run is imported a step at a time and
  still made the one lookups read all at once (spec-05 §5.7).

  A corpus held in a schema of its own — `musicbrainz`, `open_library` — is imported into
  a staging schema beside it, named `<schema>_incoming` and marked with the snapshot it
  belongs to. Each table is made, filled and indexed in one transaction, so a table staged
  is a table whole and the tables staged so far say how far the import has got. Once every
  table is staged, the two schemas are exchanged in the same transaction as the snapshot
  is marked imported: a lookup sees the snapshot that was in use until the transaction
  commits, and the new one after.

  **A staging schema is one snapshot's.** One left by another snapshot's import is not
  this one's to continue, and continuing it raises; beginning again replaces it.
  """

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot

  @typedoc """
  What a lookup needs of a table once its rows are in: a constraint added as written, or
  a unique or plain index on the columns named.
  """
  @type index :: String.t() | {:unique, String.t()} | {:index, String.t()}

  @doc """
  Begins staging `snapshot` beside `schema`, replacing whatever staging schema another
  snapshot's import left.
  """
  @spec begin(String.t(), Snapshot.t()) :: :ok
  def begin(schema, %Snapshot{id: id}) do
    staging = staging(schema)

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.query!("DROP SCHEMA IF EXISTS #{staging} CASCADE")
        Repo.query!("CREATE SCHEMA #{staging}")
        Repo.query!("COMMENT ON SCHEMA #{staging} IS '#{id}'")
      end)

    :ok
  end

  @doc """
  Whether staging `snapshot` beside `schema` has begun: a staging schema is there, and is
  this snapshot's. One another snapshot's import left is not, and beginning replaces it.
  """
  @spec begun?(String.t(), Snapshot.t()) :: boolean()
  def begun?(schema, %Snapshot{id: id}) do
    case Repo.query!(
           "SELECT obj_description(oid, 'pg_namespace') FROM pg_namespace WHERE nspname = $1",
           [staging(schema)]
         ) do
      %{rows: []} -> false
      %{rows: [[owner]]} -> owner == Integer.to_string(id)
    end
  end

  @doc """
  The tables staged so far for `snapshot`, each of them whole. A staging schema belonging
  to another snapshot raises.
  """
  @spec staged(String.t(), Snapshot.t()) :: [String.t()]
  def staged(schema, %Snapshot{id: id}) do
    staging = staging(schema)

    %{rows: [[owner]]} =
      Repo.query!(
        "SELECT obj_description(oid, 'pg_namespace') FROM pg_namespace WHERE nspname = $1",
        [staging]
      )

    if owner != Integer.to_string(id) do
      raise "#{staging} belongs to snapshot #{inspect(owner)}, not #{id}"
    end

    %{rows: rows} =
      Repo.query!("SELECT table_name FROM information_schema.tables WHERE table_schema = $1", [
        staging
      ])

    List.flatten(rows)
  end

  @doc """
  Stages one table shaped like `schema`'s own: made, filled by `fill`, and indexed, in one
  transaction. `fill` is given the staged table's qualified name.
  """
  @spec load(String.t(), String.t(), (String.t() -> term()), [index()]) :: :ok
  def load(schema, table, fill, indexes) when is_function(fill, 1) do
    staged = "#{staging(schema)}.#{table}"

    {:ok, _} =
      Repo.transaction(
        fn ->
          Repo.query!("CREATE TABLE #{staged} (LIKE #{schema}.#{table})")
          fill.(staged)
          Repo.query!("SET LOCAL maintenance_work_mem = '1GB'")
          for index <- indexes, do: Repo.query!(indexed(staged, index))
        end,
        timeout: :infinity
      )

    :ok
  end

  defp indexed(staged, "ADD " <> _rest = constraint), do: "ALTER TABLE #{staged} #{constraint}"
  defp indexed(staged, {:unique, columns}), do: "CREATE UNIQUE INDEX ON #{staged} (#{columns})"
  defp indexed(staged, {:index, columns}), do: "CREATE INDEX ON #{staged} (#{columns})"

  @doc """
  Makes the staged tables the ones lookups read, and the snapshot the one in use, in one
  transaction; the tables they replace are dropped with it.
  """
  @spec exchange(String.t(), Snapshot.t()) :: Snapshot.t()
  def exchange(schema, %Snapshot{} = snapshot) do
    {:ok, imported} =
      Repo.transaction(fn ->
        Repo.query!("ALTER SCHEMA #{schema} RENAME TO #{schema}_previous")
        Repo.query!("ALTER SCHEMA #{staging(schema)} RENAME TO #{schema}")
        Repo.query!("DROP SCHEMA #{schema}_previous CASCADE")
        Corpus.imported(snapshot)
      end)

    imported
  end

  defp staging(schema), do: schema <> "_incoming"
end
