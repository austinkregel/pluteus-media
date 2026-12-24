defmodule Pluteus.Corpus.Staging do
  @moduledoc "Stages a corpus import one table at a time, then exchanges it in as one snapshot."

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot

  @typedoc "A constraint added as written, or a unique or plain index on the columns named."
  @type index :: String.t() | {:unique, String.t()} | {:index, String.t()}

  @doc "Begins staging a snapshot beside a schema, replacing any staging schema left behind."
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

  @doc "Whether staging a snapshot beside a schema has begun."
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

  @doc "The tables staged so far for a snapshot."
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

  @doc "Stages one table shaped like the schema's own, filled and indexed in one transaction."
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

  @doc "Makes the staged tables the ones lookups read, and the snapshot the one in use."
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
