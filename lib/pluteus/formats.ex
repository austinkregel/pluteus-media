defmodule Pluteus.Formats do
  @moduledoc "Identifies the format of stored bytes against PRONOM, with Siegfried."

  alias Pluteus.Storage
  alias Pluteus.Storage.Direct

  @unknown "UNKNOWN"

  @end_bytes 1_048_576

  @zip "PK\x03\x04"
  @ole2 <<0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1>>

  @doc "The PRONOM identifier of the bytes at a location."
  @spec identify(String.t()) :: {:ok, String.t()} | {:error, term()}
  def identify(location), do: location |> Storage.path() |> identify_file()

  @doc "Identifies a file at a path, from its two ends where it is large and not a container."
  @spec identify_file(Path.t()) :: {:ok, String.t()} | {:error, term()}
  def identify_file(path) do
    with {:ok, match} <- match(path), do: {:ok, from_bytes(match)}
  end

  @doc "PRONOM's own name for the format of a file at a path, or nil where no signature matched."
  @spec name_file(Path.t()) :: {:ok, String.t() | nil} | {:error, term()}
  def name_file(path) do
    with {:ok, match} <- match(path) do
      {:ok, if(from_bytes(match) == @unknown, do: nil, else: Map.fetch!(match, "format"))}
    end
  end

  defp match(path) do
    case ends(path) do
      :whole -> match_file(path)
      {:ok, ends} -> match_ends(Path.basename(path), ends)
      {:error, reason} -> {:error, reason}
    end
  end

  defp ends(path) do
    case Direct.stat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 2 * @end_bytes ->
        with {:ok, device} <- :file.open(path, [:read, :raw, :binary]) do
          read = :file.pread(device, [{0, @end_bytes}, {size - @end_bytes, @end_bytes}])
          :ok = :file.close(device)
          unless_a_container(read)
        end

      _small_or_unreadable ->
        :whole
    end
  end

  defp unless_a_container({:ok, [@zip <> _rest, _tail]}), do: :whole
  defp unless_a_container({:ok, [@ole2 <> _rest, _tail]}), do: :whole

  defp unless_a_container({:ok, [head, tail]}) when is_binary(head) and is_binary(tail),
    do: {:ok, [head, tail]}

  defp unless_a_container({:ok, _shortened}), do: :whole
  defp unless_a_container({:error, reason}), do: {:error, reason}

  defp match_ends(name, ends) do
    directory = Path.join(System.tmp_dir!(), "ends-#{System.unique_integer([:positive])}")
    File.mkdir_p!(directory)

    try do
      path = Path.join(directory, name)
      File.write!(path, ends)
      match_file(path)
    after
      File.rm_rf!(directory)
    end
  end

  defp match_file(path) do
    case System.cmd(siegfried!(), ["-json", path]) do
      {report, 0} -> report |> Jason.decode!() |> from_report()
      {output, status} -> {:error, {:siegfried, status, String.trim(output)}}
    end
  end

  @spec unknown() :: String.t()
  def unknown, do: @unknown

  defp from_report(%{"files" => [%{"errors" => "", "matches" => matches}]}) do
    {:ok, Enum.find(matches, &(&1["ns"] == "pronom"))}
  end

  defp from_report(%{"files" => [%{"errors" => errors}]}) do
    {:error, {:siegfried, errors}}
  end

  defp from_bytes(%{"id" => @unknown}), do: @unknown

  defp from_bytes(%{"id" => id, "warning" => warning}) do
    if String.contains?(warning, "match on extension only"), do: @unknown, else: id
  end

  defp siegfried! do
    System.find_executable("sf") ||
      raise "the sf executable is not on the PATH; format identification needs Siegfried"
  end
end
