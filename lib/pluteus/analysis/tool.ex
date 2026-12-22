defmodule Pluteus.Analysis.Tool do
  @moduledoc "The contract every analysing tool implements."

  @type description :: %{name: String.t(), version: String.t(), schema_version: pos_integer()}

  @type request :: %{
          path: Path.t(),
          stream_index: non_neg_integer() | nil,
          start_ms: non_neg_integer() | nil,
          end_ms: non_neg_integer() | nil
        }

  @type failure :: {:error, :transient | :permanent, term()}

  @callback describe() :: {:ok, description()} | failure()
  @callback analyse(request()) :: {:ok, map()} | failure()
end
