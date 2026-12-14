defmodule Pluteus.Formats do
  @moduledoc """
  Identifies the format of stored bytes against PRONOM (spec-03 §6).

  Siegfried (`sf`) is run over the file. A match is accepted only where a signature
  was found in the content. A match on the file extension alone, and a file Siegfried
  cannot place, is `"UNKNOWN"`, PRONOM's own term.

  No Elixir package performs PRONOM identification. The `sf` binary the image installs
  is run as a separate process.
  """

  alias Pluteus.Storage

  @unknown "UNKNOWN"

  @doc """
  The PRONOM identifier of the bytes at a location.

  Returns `{:error, reason}` where the bytes cannot be read.
  """
  @spec identify(String.t()) :: {:ok, String.t()} | {:error, term()}
  def identify(location), do: location |> Storage.path() |> identify_file()

  @doc """
  Identifies a file that is not at a location, such as a file still in the inbox.
  """
  @spec identify_file(Path.t()) :: {:ok, String.t()} | {:error, term()}
  def identify_file(path) do
    with {:ok, match} <- match(path), do: {:ok, from_bytes(match)}
  end

  @doc """
  PRONOM's own name for the format of a file anywhere, for a person to read, or nil where
  no signature matched its content.
  """
  @spec name_file(Path.t()) :: {:ok, String.t() | nil} | {:error, term()}
  def name_file(path) do
    with {:ok, match} <- match(path) do
      {:ok, if(from_bytes(match) == @unknown, do: nil, else: Map.fetch!(match, "format"))}
    end
  end

  # What PRONOM's signatures answer for one file.
  defp match(path) do
    # The report is read from standard output. A complaint about the file is in the report
    # under `errors`, and from_report/1 reads it there.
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
