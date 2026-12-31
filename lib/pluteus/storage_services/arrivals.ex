defmodule Pluteus.StorageServices.Arrivals do
  @moduledoc "The files storage services send, in primary storage until they have been read."

  alias Pluteus.Storage

  @folder "arrivals"
  @untouched_seconds 3_600

  @doc "The folder of primary storage they are in."
  @spec folder() :: String.t()
  def folder, do: @folder

  @doc "Where the sound of an asset is once all of it has arrived."
  @spec location(Ecto.UUID.t()) :: String.t()
  def location(asset_id), do: Path.join(@folder, asset_id)

  @doc "Where what is sent under a lease is while it arrives."
  @spec arriving(Ecto.UUID.t()) :: String.t()
  def arriving(lease), do: Path.join(@folder, lease <> ".part")

  @doc "Writes a part at its offset, over whatever was held from there on."
  @spec write(Ecto.UUID.t(), non_neg_integer(), binary()) :: :ok | {:error, :out_of_place}
  def write(lease, offset, bytes) do
    path = Storage.path(arriving(lease))
    File.mkdir_p!(Path.dirname(path))

    File.open!(path, [:read, :write, :raw, :binary], fn file ->
      {:ok, held} = :file.position(file, :eof)

      if offset > held do
        {:error, :out_of_place}
      else
        {:ok, ^offset} = :file.position(file, offset)
        :ok = :file.truncate(file)
        :ok = :file.write(file, bytes)
      end
    end)
  end

  @doc "Keeps what arrived under a lease as the sound of an asset."
  @spec keep(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok
  def keep(lease, asset_id), do: Storage.rename(arriving(lease), location(asset_id))

  @doc "Removes what arrived under a lease, where anything did."
  @spec discard(Ecto.UUID.t()) :: :ok
  def discard(lease), do: remove(arriving(lease))

  @doc "Removes the sound of an asset, where it had arrived."
  @spec drop(Ecto.UUID.t()) :: :ok
  def drop(asset_id), do: remove(location(asset_id))

  @doc "Removes every file that is neither named here nor written lately."
  @spec sweep([String.t()], DateTime.t()) :: :ok
  def sweep(kept, now) do
    kept = MapSet.new(kept, &Path.basename/1)
    before = DateTime.to_unix(now) - @untouched_seconds

    for name <- names(), name not in kept, untouched_since?(name, before) do
      :ok = remove(Path.join(@folder, name))
    end

    :ok
  end

  defp names do
    case File.ls(Storage.path(@folder)) do
      {:ok, names} -> names
      {:error, :enoent} -> []
    end
  end

  defp untouched_since?(name, before) do
    case Storage.stat(Path.join(@folder, name)) do
      {:ok, %{mtime: mtime}} -> mtime <= before
      {:error, :enoent} -> false
    end
  end

  defp remove(location) do
    case Storage.delete(location) do
      :ok -> :ok
      {:error, :enoent} -> :ok
    end
  end
end
