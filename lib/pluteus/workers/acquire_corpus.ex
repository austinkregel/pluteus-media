defmodule Pluteus.Workers.AcquireCorpus do
  @moduledoc "Keeps one fetched corpus current."

  use Oban.Worker,
    queue: :corpora,
    max_attempts: 5,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Corpus.Acquire
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Workers.Corpora
  alias Pluteus.Workers.FetchCorpusFile
  alias Pluteus.Workers.ImportCorpus

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"corpus" => corpus}} = job) do
    if Acquire.due?(corpus), do: begin(job, corpus), else: :ok
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Corpora.backoff(attempt)

  defp begin(job, corpus) do
    case Acquire.begin(corpus) do
      {:ok, %Snapshot{state: :fetching} = snapshot, announced} ->
        for {file, said} <- Acquire.outstanding(snapshot, announced) do
          {:ok, _job} = snapshot |> FetchCorpusFile.new_for(file, said) |> Oban.insert()
        end

        :ok

      {:ok, %Snapshot{state: :verified} = snapshot, _announced} ->
        {:ok, _job} = snapshot |> ImportCorpus.new_for() |> Oban.insert()
        :ok

      {:ok, %Snapshot{state: state}, _announced} when state in [:imported, :refused] ->
        :ok

      {:error, stopped} ->
        Corpora.stopped(job, corpus, stopped)
    end
  end
end
