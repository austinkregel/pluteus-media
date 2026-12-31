defmodule Pluteus.Workers.ScheduleAnalysis do
  @moduledoc "Queues one analysis per due input, for each analyser that can describe itself, a library's only in the reading hours."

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
      Enum.flat_map(Analysis.analysers(), fn analyser ->
        case Analysis.describe(analyser) do
          {:ok, %{tools: tools}} ->
            schedule(Atom.to_string(analyser), tools)
            []

          {:error, _kind, reason} ->
            [{analyser, reason}]
        end
      end)

    if unavailable == [], do: :ok, else: {:error, {:analysers_unavailable, unavailable}}
  end

  defp schedule(analyser, tools) do
    {library, stored} =
      tools |> Analysis.due() |> with_masters() |> Enum.split_with(&in_a_library_root?/1)

    for {input, due, _master} <- stored ++ library_next(library, analyser) do
      {:ok, _job} =
        %{
          analyser: analyser,
          tools: Map.new(due, &{&1.name, &1.version}),
          input_id: input.input_id
        }
        |> AnalyseInput.new()
        |> Oban.insert()
    end
  end

  defp with_masters(due) do
    masters =
      due
      |> Enum.map(fn {input, _tools} -> input.source_id end)
      |> Enum.uniq()
      |> Normalize.masters_of()

    Enum.map(due, fn {input, tools} ->
      {input, tools, Map.fetch!(masters, {input.source_id, input.part_sequence})}
    end)
  end

  defp in_a_library_root?({_input, _tools, master}), do: Storage.library?(master.location)

  defp library_next(library, analyser) do
    if ReadingHours.open?() do
      waiting = waiting(analyser)

      {queued, others} =
        Enum.split_with(library, fn {input, _tools, _master} -> input.input_id in waiting end)

      ReadingHours.next(others, :analysis_bytes, Enum.sum_by(queued, &size_of/1), &size_of/1)
    else
      []
    end
  end

  defp size_of({_input, _tools, master}), do: master.size

  defp waiting(analyser) do
    worker = inspect(AnalyseInput)

    MapSet.new(
      Jobs.Repo.all(
        from j in Oban.Job,
          where: j.worker == ^worker and j.state in @unfinished,
          where: fragment("?->>'analyser'", j.args) == ^analyser,
          select: fragment("?->>'input_id'", j.args)
      )
    )
  end
end
