defmodule Pluteus.Storage do
  @moduledoc "Where asset bytes are: primary storage, or a library root the deployment only reads."

  alias Pluteus.Library

  @library "library:"

  @sample_bytes 1_048_576

  @spec root() :: Path.t()
  def root do
    :pluteus
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:root)
  end

  @doc "The absolute path a location names, raising for one that would escape its root."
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

  @doc "The location of a file in a library root, from the root's name and the file's path."
  @spec library_location(String.t(), String.t()) :: String.t()
  def library_location(root_name, relative) do
    %Library.Root{} = Library.root!(root_name)
    @library <> root_name <> ":" <> relative
  end

  @doc "Whether a location is in a library root rather than in primary storage."
  @spec library?(String.t()) :: boolean()
  def library?(@library <> _rest), do: true
  def library?(location) when is_binary(location), do: false

  @doc "The SQL `LIKE` pattern every library location matches and no primary storage location does."
  @spec library_pattern() :: String.t()
  def library_pattern, do: @library <> "%"

  @doc "The root a library location is in and the path relative to it."
  @spec library_parts!(String.t()) :: {Library.Root.t(), String.t()}
  def library_parts!(location) do
    {name, relative} = library_name_and_path!(location)
    {Library.root!(name), relative}
  end

  @doc "The name of the root a library location is in and the path relative to it."
  @spec library_name_and_path!(String.t()) :: {String.t(), String.t()}
  def library_name_and_path!(@library <> rest = location) do
    case String.split(rest, ":", parts: 2) do
      [name, relative] when relative != "" -> {name, relative}
      _malformed -> raise ArgumentError, "not a library location: #{inspect(location)}"
    end
  end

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

  @doc "The first bytes at a location."
  @spec leading(String.t(), pos_integer()) :: binary()
  def leading(location, count), do: location |> path() |> leading_file(count)

  @doc "The first bytes of a file that is not at a location."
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

  @doc "The digest of the bytes at a location, as lowercase hex."
  @spec digest(String.t(), :crypto.hash_algorithm()) :: {:ok, String.t()} | {:error, term()}
  def digest(location, algorithm), do: location |> path() |> digest_file(algorithm)

  @doc "The digest of a file anywhere, as lowercase hex."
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

  @doc "The largest file whose sample is every byte of it."
  @spec sampled_whole_bytes() :: pos_integer()
  def sampled_whole_bytes, do: 3 * @sample_bytes

  @doc "The digest of the start, middle and end of a file of a known size, as lowercase hex."
  @spec sample_file(Path.t(), non_neg_integer()) :: {:ok, String.t()} | {:error, term()}
  def sample_file(file, size) do
    if size <= sampled_whole_bytes(),
      do: digest_file(file, :sha256),
      else: sample_parts(file, size)
  end

  defp sample_parts(file, size) do
    places = [
      {0, @sample_bytes},
      {div(size - @sample_bytes, 2), @sample_bytes},
      {size - @sample_bytes, @sample_bytes}
    ]

    case :file.open(file, [:read, :raw, :binary]) do
      {:ok, device} ->
        read = :file.pread(device, places)
        :ok = :file.close(device)
        sample_of(read)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp sample_of({:error, reason}), do: {:error, reason}

  defp sample_of({:ok, parts}) do
    if Enum.all?(parts, &(is_binary(&1) and byte_size(&1) == @sample_bytes)),
      do: {:ok, :sha256 |> :crypto.hash(parts) |> Base.encode16(case: :lower)},
      else: {:error, :changed}
  end

  @doc "What an asset records about the bytes at a location: their size and digest."
  @spec measure(String.t()) :: {:ok, map()} | {:error, term()}
  def measure(location) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path(location)),
         {:ok, digest} <- digest(location, :sha256) do
      {:ok, %{size: size, digest: digest, digest_algorithm: "sha-256"}}
    end
  end

  @doc "The size and modification time, in seconds, of the file at a location."
  @spec stat(String.t()) :: {:ok, %{size: non_neg_integer(), mtime: integer()}} | {:error, term()}
  def stat(location) do
    case File.stat(path(location), time: :posix) do
      {:ok, %File.Stat{size: size, mtime: mtime}} -> {:ok, %{size: size, mtime: mtime}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Moves a file from outside primary storage to a location by renaming it."
  @spec rename_in(Path.t(), String.t()) :: :ok | {:error, File.posix()}
  def rename_in(source, location) do
    target = owned_path!(location)
    File.mkdir_p!(Path.dirname(target))
    File.rename(source, target)
  end

  @doc "Moves the file at one location to another, replacing whatever is there in one step."
  @spec rename(String.t(), String.t()) :: :ok
  def rename(from, to) do
    target = owned_path!(to)
    File.mkdir_p!(Path.dirname(target))
    File.rename!(owned_path!(from), target)
  end

  @doc "Copies a file from outside primary storage to a location, leaving the source."
  @spec copy_in(Path.t(), String.t()) :: :ok
  def copy_in(source, location) do
    target = owned_path!(location)
    File.mkdir_p!(Path.dirname(target))
    File.cp!(source, target)
  end

  @spec exists?(String.t()) :: boolean()
  def exists?(location), do: location |> path() |> File.exists?()

  @doc "Removes the bytes at a location in primary storage."
  @spec delete(String.t()) :: :ok | {:error, File.posix()}
  def delete(location), do: location |> owned_path!() |> File.rm()
end
