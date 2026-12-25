defmodule Pluteus.Workers.ScheduleAnalysis do
  @moduledoc "Queues one analysis per due input, for each tool that can describe itself, a library's only in the reading hours."

  use Oban.Worker,
    queue: :analysis,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Analysis
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Jobs
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Storage
  alias Pluteus.Workers.AnalyseInput

  @unfinished ~w(available scheduled executing retryable)

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    unavailable =
      Enum.flat_map(Analysis.tools(), fn tool ->
        case Analysis.describe(tool) do
          {:ok, description} ->
            schedule(tool, description)
            []

          {:error, _kind, reason} ->
            [{tool, reason}]
        end
      end)

    if unavailable == [], do: :ok, else: {:error, {:tools_unavailable, unavailable}}
  end

  defp schedule(tool, %{name: name, version: version}) do
    {library, stored} =
      name |> Analysis.due(version) |> with_masters() |> Enum.split_with(&in_a_library_root?/1)

    for {input, _master} <- stored ++ library_next(library, tool, version) do
      {:ok, _job} =
        %{tool: Atom.to_string(tool), version: version, input_id: input.input_id}
        |> AnalyseInput.new()
        |> Oban.insert()
    end
  end

  defp with_masters(inputs) do
    masters = Normalize.masters_of(inputs |> Enum.map(& &1.source_id) |> Enum.uniq())
    Enum.map(inputs, &{&1, Map.fetch!(masters, {&1.source_id, &1.part_sequence})})
  end

  defp in_a_library_root?({_input, master}), do: Storage.library?(master.location)

  defp library_next(library, tool, version) do
    if ReadingHours.open?() do
      waiting = waiting(Atom.to_string(tool), version)

      {queued, others} =
        Enum.split_with(library, fn {input, _master} -> input.input_id in waiting end)

      ReadingHours.next(others, :analysis_bytes, Enum.sum_by(queued, &size_of/1), &size_of/1)
    else
      []
    end
  end

  defp size_of({_input, master}), do: master.size

  defp waiting(tool, version) do
    worker = inspect(AnalyseInput)

    MapSet.new(
      Jobs.Repo.all(
        from j in Oban.Job,
          where: j.worker == ^worker and j.state in @unfinished,
          where: fragment("?->>'tool'", j.args) == ^tool,
          where: fragment("?->>'version'", j.args) == ^version,
          select: fragment("?->>'input_id'", j.args)
      )
    )
  end
end
