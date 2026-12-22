defmodule Pluteus.Corpus.MusicBrainz do
  @moduledoc "Imports a verified MusicBrainz dump into the corpora's database, step by step."

  alias Ecto.Adapters.SQL
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Corpus.Staging
  alias Pluteus.Matching.Registry

  @corpus "musicbrainz"
  @archive "mbdump.tar.bz2"
  @schema "musicbrainz"

  @indexes %{
    "recording" => ["ADD PRIMARY KEY (id)", {:unique, "gid"}],
    "recording_gid_redirect" => ["ADD PRIMARY KEY (gid)"],
    "track" => ["ADD PRIMARY KEY (id)", {:unique, "gid"}, {:index, "medium, position"}],
    "track_gid_redirect" => ["ADD PRIMARY KEY (gid)"],
    "medium" => ["ADD PRIMARY KEY (id)"],
    "medium_cdtoc" => [{:index, "cdtoc"}],
    "cdtoc" => ["ADD PRIMARY KEY (id)", {:index, "discid"}],
    "release" => ["ADD PRIMARY KEY (id)", {:unique, "gid"}],
    "release_gid_redirect" => ["ADD PRIMARY KEY (gid)"],
    "release_group" => ["ADD PRIMARY KEY (id)", {:unique, "gid"}],
    "release_group_gid_redirect" => ["ADD PRIMARY KEY (gid)"],
    "work" => ["ADD PRIMARY KEY (id)", {:unique, "gid"}],
    "work_gid_redirect" => ["ADD PRIMARY KEY (gid)"],
    "isrc" => [{:index, "isrc"}]
  }

  @typedoc "The step a run took, where the import is not yet whole."
  @type step :: :extracted | {:loaded, String.t()}

  @doc "Takes the next import step, or imports the snapshot once every step is taken."
  @spec import_snapshot(Snapshot.t()) :: {:continuing, step()} | Snapshot.t()
  def import_snapshot(%Snapshot{corpus: @corpus, state: :verified} = snapshot) do
    directory = Corpus.snapshot_directory(@corpus, snapshot.stated_on)
    extracted = Path.join(directory, "extracted")
    %{tables: tables} = Registry.dump!(@corpus)

    if File.dir?(extracted) do
      case Enum.reject(tables, &(&1 in Staging.staged(@schema, snapshot))) do
        [table | _rest] ->
          path = Path.join([extracted, "mbdump", table])
          Staging.load(@schema, table, &copy(&1, path), Map.fetch!(@indexes, table))
          {:continuing, {:loaded, table}}

        [] ->
          imported = Staging.exchange(@schema, snapshot)
          File.rm_rf!(directory)
          imported
      end
    else
      extract(snapshot, directory, extracted, tables)
    end
  end

  defp extract(snapshot, directory, extracted, tables) do
    extracting = Path.join(directory, "extracting")
    File.rm_rf!(extracting)
    File.mkdir_p!(extracting)

    members = ["SCHEMA_SEQUENCE" | Enum.map(tables, &("mbdump/" <> &1))]
    archive = Path.join(directory, @archive)

    tar = ["--use-compress-program=lbzip2", "-xf", archive, "-C", extracting | members]

    case System.cmd("tar", tar, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> raise "extracting #{archive} exited #{status}: #{output}"
    end

    %{schema_sequence: held_for} = Registry.dump!(@corpus)
    stated = extracting |> Path.join("SCHEMA_SEQUENCE") |> File.read!() |> String.trim()

    if stated == Integer.to_string(held_for) do
      File.rename!(extracting, extracted)
      Staging.begin(@schema, snapshot)
      {:continuing, :extracted}
    else
      File.rm_rf!(extracting)

      Corpus.refused(snapshot, "schema_sequence_differs", %{
        "stated" => stated,
        "held_for" => held_for
      })
    end
  end

  defp copy(staged, path) do
    rows = File.stream!(path, 1_048_576)
    %SQL.Stream{} = Enum.into(rows, SQL.stream(Repo, "COPY #{staged} FROM STDIN"))
  end
end
