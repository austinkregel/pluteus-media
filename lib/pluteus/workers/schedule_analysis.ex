defmodule Pluteus.Workers.ScheduleAnalysis do
  @moduledoc "Queues one analysis per due input, for each analyser that can describe itself, a library's once its sound has arrived."

  use Oban.Worker,
    queue: :analysis,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Analysis
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias Pluteus.Workers.AnalyseInput

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    described = Enum.map(Analysis.analysers(), &{&1, Analysis.describe(&1)})

    due =
      for {analyser, {:ok, %{tools: tools}}} <- described, one <- due(analyser, tools), do: one

    unavailable = for {analyser, {:error, _kind, reason}} <- described, do: {analyser, reason}

    {library, stored} = Enum.split_with(due, &Storage.library?(&1.master.location))
    wanted = library |> Enum.map(& &1.master.id) |> Enum.uniq()
    if unavailable == [], do: :ok = StorageServices.want_only(wanted)
    arrived = StorageServices.arrived(wanted)

    Enum.each(stored, &queue/1)
    for one <- library, one.master.id in arrived, do: queue(one)

    if unavailable == [], do: :ok, else: {:error, {:analysers_unavailable, unavailable}}
  end

  defp due(analyser, tools) do
    due = Analysis.due(tools)

    masters =
      due
      |> Enum.map(fn {input, _tools} -> input.source_id end)
      |> Enum.uniq()
      |> Normalize.masters_of()

    for {input, tools} <- due do
      %{
        analyser: analyser,
        tools: Map.new(tools, &{&1.name, &1.version}),
        input_id: input.input_id,
        master: Map.fetch!(masters, {input.source_id, input.part_sequence})
      }
    end
  end

  defp queue(due) do
    {:ok, _job} =
      due
      |> Map.take([:tools, :input_id])
      |> Map.put(:analyser, Atom.to_string(due.analyser))
      |> AnalyseInput.new()
      |> Oban.insert()
  end
end
