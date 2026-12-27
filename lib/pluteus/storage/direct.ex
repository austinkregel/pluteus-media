defmodule Pluteus.Storage.Direct do
  @moduledoc "File calls made in the calling process, so that none queues behind another at the node's one file server."

  @doc "What a path holds, following a symbolic link, with its times in seconds."
  @spec stat(Path.t()) :: {:ok, File.Stat.t()} | {:error, File.posix()}
  def stat(path), do: path |> :file.read_file_info([:raw, time: :posix]) |> as_stat()

  @doc "What a path holds, a symbolic link being itself, with its times in seconds."
  @spec lstat(Path.t()) :: {:ok, File.Stat.t()} | {:error, File.posix()}
  def lstat(path), do: path |> :file.read_link_info([:raw, time: :posix]) |> as_stat()

  @doc "The same, raising where the path cannot be read."
  @spec lstat!(Path.t()) :: File.Stat.t()
  def lstat!(path) do
    case lstat(path) do
      {:ok, stat} -> stat
      {:error, reason} -> raise File.Error, reason: reason, action: "read file stats", path: path
    end
  end

  @doc "Whether a path holds a regular file."
  @spec regular?(Path.t()) :: boolean()
  def regular?(path), do: File.regular?(path, [:raw])

  @doc "Opens a file for reading and closes it once the function has returned."
  @spec reading(Path.t(), (:file.fd() -> result)) :: {:ok, result} | {:error, File.posix()}
        when result: term()
  def reading(path, fun) do
    with {:ok, device} <- :file.open(path, [:read, :raw, :binary]) do
      try do
        {:ok, fun.(device)}
      after
        :ok = :file.close(device)
      end
    end
  end

  @doc "The next bytes of an open file, fewer than asked for only at its end."
  @spec read(:file.fd(), pos_integer()) :: {:ok, binary()} | :eof | {:error, File.posix()}
  def read(device, count) do
    case :file.read(device, count) do
      {:ok, bytes} when byte_size(bytes) < count -> read_on(device, count, bytes)
      read -> read
    end
  end

  defp read_on(device, count, so_far) do
    case read(device, count - byte_size(so_far)) do
      {:ok, bytes} -> {:ok, so_far <> bytes}
      :eof -> {:ok, so_far}
      {:error, reason} -> {:error, reason}
    end
  end

  defp as_stat({:ok, info}), do: {:ok, File.Stat.from_record(info)}
  defp as_stat({:error, reason}), do: {:error, reason}
end
