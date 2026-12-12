defmodule Pluteus.Storage do
  @moduledoc """
  Where asset bytes are: primary storage, the directory the deployment writes under,
  or a library root the household keeps and the deployment only reads (spec-04 §4.7).

  A location in primary storage is a path relative to the configured root. A location
  in a library root is `library:<root>:<path>` — the root's name, then the path
  relative to it — so a location says on its own which of the two it is, and every
  reader resolves it through `path/1` without knowing. A root's name is a plain
  lowercase word, so the second colon always ends it, whatever the path holds.

  This module guarantees that a location names nothing outside its root, that a
  library location is read only while its root is mounted, and that nothing is ever
  written, moved or removed at one.
  """

  alias Pluteus.Library

  @library "library:"

  @spec root() :: Path.t()
  def root do
    :pluteus
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:root)
  end

  @doc """
  The absolute path a location names.

  Raises for a location that would escape the root. A `..` segment in a
  location is not a storage layout, it is a request for a file this system
  does not own.
  """
  @spec path(String.t()) :: Path.t()
  def path(@library <> _rest = location) do
    {root, relative} = library_parts!(location)
    :ok = Library.ensure_mounted!(root)

    case Path.safe_relative(relative) do
      {:ok, safe} ->
        Path.join(root.path, safe)

      :error ->
        raise ArgumentError,
              "location escapes the library root #{root.name}: #{inspect(location)}"
    end
  end

  def path(location) do
    case location |> String.trim_leading("/") |> Path.safe_relative() do
      {:ok, relative} -> Path.join(root(), relative)
      :error -> raise ArgumentError, "location escapes primary storage: #{inspect(location)}"
    end
  end

  @doc """
  The location of a file in a library root, from the root's name and the file's path
  relative to it.
  """
  @spec library_location(String.t(), String.t()) :: String.t()
  def library_location(root_name, relative) do
    %Library.Root{} = Library.root!(root_name)
    @library <> root_name <> ":" <> relative
  end

  @doc """
  Whether a location is in a library root rather than in primary storage.
  """
  @spec library?(String.t()) :: boolean()
  def library?(@library <> _rest), do: true
  def library?(location) when is_binary(location), do: false

  @doc """
  The SQL `LIKE` pattern every location in a library root matches and no location in
  primary storage does, for a query that tells the two apart as `library?/1` does.
  """
  @spec library_pattern() :: String.t()
  def library_pattern, do: @library <> "%"

  @doc """
  The root a library location is in and the path relative to it.
  """
  @spec library_parts!(String.t()) :: {Library.Root.t(), String.t()}
  def library_parts!(location) do
    {name, relative} = library_name_and_path!(location)
    {Library.root!(name), relative}
  end

  @doc """
  The name of the root a library location is in and the path relative to it, read from
  the location alone: what a record says, whether or not that root is still configured.
  """
  @spec library_name_and_path!(String.t()) :: {String.t(), String.t()}
  def library_name_and_path!(@library <> rest = location) do
    case String.split(rest, ":", parts: 2) do
      [name, relative] when relative != "" -> {name, relative}
      _malformed -> raise ArgumentError, "not a library location: #{inspect(location)}"
    end
  end

  # spec-04 §4.7: the deployment writes nothing in a library root. Every primitive that
  # writes, moves or removes bytes resolves its location through this, so a library
  # location reaching one is refused before any file is touched.
  defp owned_path!(@library <> _rest = location) do
    {root, _relative} = library_parts!(location)

    raise ArgumentError,
          "#{inspect(location)} is in the library root #{root.name}, which the deployment " <>
            "never writes to"
  end

  defp owned_path!(location), do: path(location)

  @spec put(String.t(), iodata()) :: :ok
  def put(location, bytes) do
    target = owned_path!(location)
    File.mkdir_p!(Path.dirname(target))
    File.write!(target, bytes)
  end

  @spec read(String.t()) :: binary()
  def read(location), do: location |> path() |> File.read!()

  @doc """
  The first bytes at a location, for a decision that reads a file's head rather
  than all of it. A shorter file answers with what it has.
  """
  @spec leading(String.t(), pos_integer()) :: binary()
  def leading(location, count), do: location |> path() |> leading_file(count)

  @doc """
  The first bytes of a file that is not at a location, which is how a file still in the
  inbox is read: it is not the deployment's yet and has no location until it is.
  """
  @spec leading_file(Path.t(), pos_integer()) :: binary()
  def leading_file(file, count) do
    device = File.open!(file, [:read, :binary])

    try do
      case IO.binread(device, count) do
        :eof -> ""
        {:error, reason} -> raise File.Error, reason: reason, action: "read", path: file
        bytes -> bytes
      end
    after
      :ok = File.close(device)
    end
  end

  @doc """
  The digest of the bytes at a location, as lowercase hex.

  Read in chunks, so a file larger than memory can be checked. A file that
  cannot be opened or read returns the file system's reason: spec-03 §5.2
  records unreadable as an outcome in its own right, distinct from a mismatch.
  """
  @spec digest(String.t(), :crypto.hash_algorithm()) :: {:ok, String.t()} | {:error, term()}
  def digest(location, algorithm), do: location |> path() |> digest_file(algorithm)

  @doc """
  The digest of a file anywhere, as lowercase hex. Acquisition uses it on an
  inbox file, before its bytes are in primary storage.
  """
  @spec digest_file(Path.t(), :crypto.hash_algorithm()) :: {:ok, String.t()} | {:error, term()}
  def digest_file(file, algorithm) do
    case File.open(file, [:read, :binary]) do
      {:ok, device} ->
        result = hash_chunks(device, :crypto.hash_init(algorithm))
        :ok = File.close(device)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp hash_chunks(device, state) do
    case IO.binread(device, 1_048_576) do
      :eof -> {:ok, state |> :crypto.hash_final() |> Base.encode16(case: :lower)}
      {:error, reason} -> {:error, reason}
      chunk -> hash_chunks(device, :crypto.hash_update(state, chunk))
    end
  end

  @doc """
  What an asset records about the bytes at a location: their size and their
  digest, taken now, from the bytes themselves (spec-03 §5.1).
  """
  @spec measure(String.t()) :: {:ok, map()} | {:error, term()}
  def measure(location) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path(location)),
         {:ok, digest} <- digest(location, :sha256) do
      {:ok, %{size: size, digest: digest, digest_algorithm: "sha-256"}}
    end
  end

  @doc """
  The size and modification time of the file at a location, as the filesystem reports
  them, the time in seconds: what spec-04 §4.9 recognizes an adopted file by between
  one pass and the next.
  """
  @spec stat(String.t()) :: {:ok, %{size: non_neg_integer(), mtime: integer()}} | {:error, term()}
  def stat(location) do
    case File.stat(path(location), time: :posix) do
      {:ok, %File.Stat{size: size, mtime: mtime}} -> {:ok, %{size: size, mtime: mtime}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Moves a file from outside primary storage to a location by renaming it.

  Returns the file system's answer, so a caller can tell a rename across file
  systems (`:exdev`), which must become a copy, from any other failure.
  """
  @spec rename_in(Path.t(), String.t()) :: :ok | {:error, File.posix()}
  def rename_in(source, location) do
    target = owned_path!(location)
    File.mkdir_p!(Path.dirname(target))
    File.rename(source, target)
  end

  @doc """
  Moves the file at one location to another, replacing whatever is there in one step: a
  reader of the second location sees the file it held or the one moved, never a part.
  """
  @spec rename(String.t(), String.t()) :: :ok
  def rename(from, to) do
    target = owned_path!(to)
    File.mkdir_p!(Path.dirname(target))
    File.rename!(owned_path!(from), target)
  end

  @doc """
  Copies a file from outside primary storage to a location, leaving the source.
  """
  @spec copy_in(Path.t(), String.t()) :: :ok
  def copy_in(source, location) do
    target = owned_path!(location)
    File.mkdir_p!(Path.dirname(target))
    File.cp!(source, target)
  end

  @spec exists?(String.t()) :: boolean()
  def exists?(location), do: location |> path() |> File.exists?()

  @doc """
  Removes the bytes at a location in primary storage.

  Returns the file system's answer rather than raising, because a caller
  removing several may need to report every one that failed rather than stop
  at the first. A location in a library root raises instead: nothing the
  deployment does removes a file there, so asking to is a defect in the caller.
  """
  @spec delete(String.t()) :: :ok | {:error, File.posix()}
  def delete(location), do: location |> owned_path!() |> File.rm()
end
