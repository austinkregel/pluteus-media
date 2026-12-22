defmodule Pluteus.Ingest.Probe do
  @moduledoc "Reads a container's streams, codecs, dispositions, chapters and tags with ffprobe."

  require Logger

  alias Pluteus.Annotations
  alias Pluteus.Ingest.Streams
  alias Pluteus.Storage

  @doc "Records what the probe read of an asset's bytes as an annotation on that asset."
  @spec record(Ecto.UUID.t(), map()) :: :recorded
  def record(asset_id, probe) do
    {:ok, derivation} =
      Annotations.record_derivation(%{
        tool: "ffprobe",
        version: Streams.ffprobe_version(),
        input_id: asset_id,
        parameters: %{},
        derived_at: DateTime.utc_now()
      })

    {:ok, _} =
      Annotations.annotate(%{
        target_id: asset_id,
        body_type: "probe",
        body: probe,
        derivation_id: derivation.id
      })

    :recorded
  end

  @doc "The probe output for the bytes at a location, or ffprobe's account of why it could not read them."
  @spec probe(String.t()) :: {:ok, map()} | {:error, {:ffprobe, non_neg_integer(), String.t()}}
  def probe(location), do: location |> Storage.path() |> probe_file()

  @doc "Probes a file at a path, logging what ffprobe says of a file it read."
  @spec probe_file(Path.t()) ::
          {:ok, map()} | {:error, {:ffprobe, non_neg_integer(), String.t()}}
  def probe_file(path) do
    report = Path.join(System.tmp_dir!(), "probe-#{System.unique_integer([:positive])}.json")

    args =
      ~w(-v error -print_format json -show_format -show_streams -show_chapters) ++
        ["-o", report, path]

    try do
      case System.cmd(ffprobe!(), args, stderr_to_stdout: true) do
        {said, 0} ->
          if said != "", do: Logger.warning("ffprobe read #{path}, and said: #{said}")
          {:ok, report |> File.read!() |> Jason.decode!()}

        {said, status} ->
          {:error, {:ffprobe, status, String.trim(said)}}
      end
    after
      File.rm(report)
    end
  end

  defp ffprobe! do
    System.find_executable("ffprobe") ||
      raise "the ffprobe executable is not on the PATH; identification needs it"
  end
end
