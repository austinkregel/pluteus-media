defmodule Pluteus.Archive do
  @moduledoc "Lists what an archive holds and reads one entry out of it, with `bsdtar`."

  alias Pluteus.Storage

  @entry_ceiling 5_000

  @listing_ceiling 5_000 * 4_096

  @deadline 30_000

  @typedoc "Why an archive could not be read."
  @type refusal ::
          {:too_many, pos_integer()}
          | {:too_long, pos_integer()}
          | {:unreadable, non_neg_integer(), String.t()}
          | {:timed_out, pos_integer()}

  @doc "The names an archive holds, excluding the directories it declares."
  @spec entries(String.t()) :: {:ok, [String.t()]} | {:error, refusal()}
  def entries(location), do: location |> Storage.path() |> entries_file()

  @doc "The names an archive at a path holds, excluding the directories it declares."
  @spec entries_file(Path.t()) :: {:ok, [String.t()]} | {:error, refusal()}
  def entries_file(path) do
    case bounded(["-tf", path], @listing_ceiling) do
      {:ok, output} -> named(output)
      {:error, _refusal} = refusal -> refusal
    end
  end

  defp named(output) do
    names =
      output
      |> String.split("\n", trim: true)
      |> Enum.reject(&String.ends_with?(&1, "/"))

    if length(names) > @entry_ceiling,
      do: {:error, {:too_many, @entry_ceiling}},
      else: {:ok, names}
  end

  @doc "The bytes of one entry, refused where it is longer than `limit`."
  @spec read(String.t(), String.t(), pos_integer()) :: {:ok, binary()} | {:error, refusal()}
  def read(location, entry, limit), do: read_file(Storage.path(location), entry, limit)

  @doc "The bytes of one entry of an archive at a path, refused where it is longer than `limit`."
  @spec read_file(Path.t(), String.t(), pos_integer()) :: {:ok, binary()} | {:error, refusal()}
  def read_file(path, entry, limit), do: bounded(["-xOf", path, entry], limit)

  @doc "The most entries an archive may hold and still be read."
  @spec entry_ceiling() :: pos_integer()
  def entry_ceiling, do: @entry_ceiling

  defp bounded(args, limit) do
    port =
      Port.open({:spawn_executable, bsdtar!()}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:args, args}
      ])

    deadline = System.monotonic_time(:millisecond) + @deadline

    gather(port, limit, deadline, [], 0)
  end

  defp gather(port, limit, deadline, chunks, read) do
    remaining = deadline - System.monotonic_time(:millisecond)

    receive do
      {^port, {:data, chunk}} ->
        read = read + byte_size(chunk)

        if read > limit do
          stop(port)
          {:error, {:too_long, limit}}
        else
          gather(port, limit, deadline, [chunk | chunks], read)
        end

      {^port, {:exit_status, 0}} ->
        {:ok, joined(chunks)}

      {^port, {:exit_status, status}} ->
        {:error, {:unreadable, status, chunks |> joined() |> String.trim()}}
    after
      max(remaining, 0) ->
        stop(port)
        {:error, {:timed_out, @deadline}}
    end
  end

  defp joined(chunks), do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

  defp stop(port) do
    try do
      Port.close(port)
    catch
      :error, :badarg -> :ok
    end

    flush(port)
  end

  defp flush(port) do
    receive do
      {^port, _written} -> flush(port)
    after
      0 -> :ok
    end
  end

  defp bsdtar! do
    System.find_executable("bsdtar") ||
      raise "the bsdtar executable is not on the PATH; reading an archive needs libarchive"
  end
end
