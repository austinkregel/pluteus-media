defmodule Pluteus.Analysis.Analyser do
  @moduledoc "The contract of whatever runs one or more analysing tools."

  @type tool :: %{name: String.t(), version: String.t()}

  @type description :: %{schema_version: pos_integer(), tools: [tool(), ...]}

  @type request :: %{
          path: Path.t(),
          tools: [String.t(), ...],
          stream_index: non_neg_integer() | nil,
          start_ms: non_neg_integer() | nil,
          end_ms: non_neg_integer() | nil
        }

  @type failure :: {:error, :transient | :permanent, term()}

  @callback describe() :: {:ok, description()} | failure()
  @callback analyse(request()) :: {:ok, map()} | failure()
end
