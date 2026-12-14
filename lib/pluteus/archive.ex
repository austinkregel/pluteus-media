defmodule Pluteus.Archive do
  @moduledoc """
  Lists what an archive holds and reads one entry out of it, with `bsdtar`
  (spec-04 §5.3, [spec-10] §12.1).

  Identification corroborates a comic archive from its entries, and §12.1's page reader
  extracts page *n* to make an image profile.

  **A container's bytes say nothing about what it holds.** A `.cbz` identifies as
  `x-fmt/263`, which is any ZIP, and a `.cbr` as `fmt/613`, which is any RAR. The entries
  are the only evidence of what an archive holds.

  The entries are read by name. §4.5 prohibits consulting a *holding's* name for its own
  format; the names an archive states about itself are read.

  This parses arbitrary bytes from the inbox in a child process of the application
  (spec-04 §11). `bsdtar`'s output is read through a port under a byte ceiling and a
  deadline, and the ceiling refuses output while it is still arriving.
  """

  alias Pluteus.Storage

  # Archives declaring more entries than this are refused.
  @entry_ceiling 5_000

  # Bytes of listing output: 5,000 paths of up to 4,096 bytes each.
  @listing_ceiling 5_000 * 4_096

  # Milliseconds before `bsdtar` is abandoned.
  @deadline 30_000

  @typedoc """
  Why an archive could not be read: it declares more than the ceiling admits, it holds an
  entry longer than the caller allowed, `bsdtar` refused it, or `bsdtar` did not finish.
  """
  @type refusal ::
          {:too_many, pos_integer()}
          | {:too_long, pos_integer()}
          | {:unreadable, non_neg_integer(), String.t()}
          | {:timed_out, pos_integer()}

  @doc """
  The names an archive holds, excluding the directories it declares.
  """
  @spec entries(String.t()) :: {:ok, [String.t()]} | {:error, refusal()}
  def entries(location), do: location |> Storage.path() |> entries_file()

  @doc """
  The same, for an archive at a path.
  """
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

  @doc """
  The bytes of one entry, refused where it is longer than `limit`.

  The limit is the caller's. An entry longer than it is refused, not truncated.
  """
  @spec read(String.t(), String.t(), pos_integer()) :: {:ok, binary()} | {:error, refusal()}
  def read(location, entry, limit), do: read_file(Storage.path(location), entry, limit)

  @doc """
  The same, for an archive at a path.
  """
  @spec read_file(Path.t(), String.t(), pos_integer()) :: {:ok, binary()} | {:error, refusal()}
  def read_file(path, entry, limit), do: bounded(["-xOf", path, entry], limit)

  @doc """
  The most entries an archive may hold and still be read.
  """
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

  # Abandoning a port leaves whatever it had already written queued in this process's
  # mailbox, where the next `receive` in the stage would read it, so the close is followed
  # by a flush of everything still addressed from it.
  #
  # `bsdtar` may exit between the decision to abandon it and the close, and closing a port
  # that has closed itself raises.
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
