defmodule Pluteus.AnalysisTools do
  @moduledoc "Analysers that behave, or break the contract, as a test needs."

  defmodule Second do
    @moduledoc "A well-behaved analyser of one tool whose version the test process chooses."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe do
      version = Process.get(:second_tool_version, "1")
      {:ok, %{schema_version: 2, tools: [%{name: "second-tool", version: version}]}}
    end

    @impl true
    def analyse(request) do
      {:ok,
       %{
         "schema_version" => 2,
         "tools" => %{
           "second-tool" => %{"measurements" => %{"duration_hint" => byte_size(request.path)}}
         }
       }}
    end
  end

  defmodule Pair do
    @moduledoc "Runs two tools, tells the test process which it was asked for, and leaves one unmeasured when told to."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe do
      {:ok,
       %{
         schema_version: 2,
         tools: [
           %{name: "left-tool", version: Process.get(:left_tool_version, "1")},
           %{name: "right-tool", version: "1"}
         ]
       }}
    end

    @impl true
    def analyse(request) do
      send(self(), {:asked_for, request.tools})
      {:ok, %{"schema_version" => 2, "tools" => Map.new(request.tools, &{&1, answer(&1)})}}
    end

    defp answer(name) do
      if name == Process.get(:unmeasured_tool),
        do: %{"unmeasured" => %{"unfingerprintable" => "ERROR: Empty fingerprint\n"}},
        else: %{"measurements" => %{"measured_by" => name}}
    end
  end

  defmodule Undefined do
    @moduledoc "Answers with measurements that omit the field the registry names."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe do
      {:ok, %{schema_version: 2, tools: [%{name: "pluteus-native", version: "undefined-case"}]}}
    end

    @impl true
    def analyse(_request) do
      {:ok,
       %{
         "schema_version" => 2,
         "tools" => %{"pluteus-native" => %{"measurements" => %{"spectral_centroid" => 0.0}}}
       }}
    end
  end

  defmodule Positional do
    @moduledoc "Returns a vector whose meaning is its order."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe,
      do: {:ok, %{schema_version: 2, tools: [%{name: "positional-tool", version: "1"}]}}

    @impl true
    def analyse(_request) do
      {:ok,
       %{
         "schema_version" => 2,
         "tools" => %{"positional-tool" => %{"measurements" => %{"mfcc" => [1.0, 2.0, 3.0]}}}
       }}
    end
  end

  defmodule UnknownSchema do
    @moduledoc "Speaks a wire schema the deployment has never seen."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe, do: {:ok, %{schema_version: 99, tools: [%{name: "future-tool", version: "1"}]}}

    @impl true
    def analyse(_request) do
      {:ok,
       %{"schema_version" => 99, "tools" => %{"future-tool" => %{"measurements" => %{"x" => 1}}}}}
    end
  end

  defmodule Silent do
    @moduledoc "Answers without a word on the tool it was asked for."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe, do: {:ok, %{schema_version: 2, tools: [%{name: "silent-tool", version: "1"}]}}

    @impl true
    def analyse(_request), do: {:ok, %{"schema_version" => 2, "tools" => %{}}}
  end

  defmodule Undecodable do
    @moduledoc "Fails the same way on every attempt."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe do
      version = Process.get(:strict_tool_version, "1")
      {:ok, %{schema_version: 2, tools: [%{name: "strict-tool", version: version}]}}
    end

    @impl true
    def analyse(_request), do: {:error, :permanent, :no_samples_decoded}
  end

  defmodule Raising do
    @moduledoc "Raises on every analysis."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe, do: {:ok, %{schema_version: 2, tools: [%{name: "raising-tool", version: "1"}]}}

    @impl true
    def analyse(_request), do: raise("the tool fell over")
  end

  defmodule Away do
    @moduledoc "Cannot be reached."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe, do: {:error, :transient, :econnrefused}

    @impl true
    def analyse(_request), do: {:error, :transient, :econnrefused}
  end

  defmodule Unavailable do
    @moduledoc "Answers its description and then times out on every analysis."
    @behaviour Pluteus.Analysis.Analyser

    @impl true
    def describe, do: {:ok, %{schema_version: 2, tools: [%{name: "flaky-tool", version: "1"}]}}

    @impl true
    def analyse(_request), do: {:error, :transient, :timeout}
  end
end
