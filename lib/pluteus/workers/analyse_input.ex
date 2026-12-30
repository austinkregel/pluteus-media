defmodule Pluteus.Workers.AnalyseInput do
  @moduledoc "Runs the tools of one analyser over one input."

  use Oban.Worker,
    queue: :analysis,
    max_attempts: 4,
    priority: 1,
    unique: [keys: [:analyser, :input_id], states: :incomplete, period: :infinity]

  alias Pluteus.Analysis

  @impl Oban.Worker
  def perform(%Oban.Job{args: args, attempt: attempt, max_attempts: max_attempts}) do
    analyser = String.to_existing_atom(args["analyser"])

    with {:ok, %{tools: described}} <- Analysis.describe(analyser),
         {:ok, tools} <- at_their_versions(args["tools"], described),
         %{} = input <- Analysis.input(args["input_id"]) do
      run(analyser, input, tools, attempt, max_attempts)
    else
      :changed -> {:cancel, :tool_version_changed}
      nil -> {:cancel, :input_no_longer_analysable}
      {:error, _kind, reason} -> {:error, reason}
    end
  end

  defp at_their_versions(asked, described) do
    tools = Enum.filter(described, &(asked[&1.name] == &1.version))
    if length(tools) == map_size(asked), do: {:ok, tools}, else: :changed
  end

  defp run(analyser, input, tools, attempt, max_attempts) do
    case Analysis.analyse(analyser, input, tools) do
      {:error, :transient, reason} when attempt >= max_attempts ->
        {:ok, _failed} = Analysis.exhausted(tools, input, reason)
        {:error, reason}

      {:error, :transient, reason} ->
        {:error, reason}

      {:error, :not_arrived} ->
        {:cancel, :sound_not_arrived}

      {:ok, _outcomes} ->
        :ok
    end
  end
end
