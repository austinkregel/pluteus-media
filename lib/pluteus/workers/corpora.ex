defmodule Pluteus.Workers.Corpora do
  @moduledoc "What the jobs keeping a corpus current share."

  alias Pluteus.Ingest
  alias Pluteus.Ingest.FindingWords

  @doc "The seconds to wait before the next attempt at a corpus."
  @spec backoff(pos_integer()) :: pos_integer()
  def backoff(attempt), do: 600 * Integer.pow(2, attempt - 1)

  @doc "An attempt that stopped, retried or recorded as a finding against the corpus."
  @spec stopped(Oban.Job.t(), String.t(), term()) :: {:error, term()}
  def stopped(%Oban.Job{attempt: last, max_attempts: last}, corpus, stopped) do
    Ingest.record_finding(%{
      stage: :corpus,
      kind: "transient_failure_exhausted",
      permanent: false,
      corpus: corpus,
      detail: Map.put(FindingWords.cause(stopped), "attempts", last)
    })

    {:error, stopped}
  end

  def stopped(_job, _corpus, stopped), do: {:error, stopped}
end
