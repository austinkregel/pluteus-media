defmodule Pluteus.Formats do
  @moduledoc "Identifies the format of stored bytes against PRONOM, with Siegfried."

  alias Pluteus.Storage

  @unknown "UNKNOWN"

  @doc "The PRONOM identifier of the bytes at a location."
  @spec identify(String.t()) :: {:ok, String.t()} | {:error, term()}
  def identify(location), do: location |> Storage.path() |> identify_file()

  @doc "Identifies a file at a path."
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
