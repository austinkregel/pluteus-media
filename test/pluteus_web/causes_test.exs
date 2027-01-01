defmodule PluteusWeb.CausesTest do
  @moduledoc "The errors jobs record, said as their causes."

  use ExUnit.Case, async: true

  import Pluteus.JobFixtures

  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.FetchCorpusFile
  alias Pluteus.Workers.ResolveCredits
  alias PluteusWeb.Causes

  defp said(error), do: error |> Causes.of() |> Causes.said()

  test "nothing answering at an address names the address" do
    assert said(unreachable(AnalyseInput, ~c"sidecar", 8000)) ==
             "sidecar:8000 unreachable · Connection refused"
  end

  test "a missing MusicBrainz contact names the setting" do
    error = returned(ResolveCredits, {:cancel, :no_musicbrainz_contact_configured})
    assert said(error) == "No MusicBrainz contact · MUSICBRAINZ_CONTACT not set"
  end

  test "a job stopped at its time limit gives the limit" do
    error = "** (Oban.TimeoutError) Pluteus.Workers.AnalyseInput timed out after 3600000ms"
    assert said(error) == "Timed out after 1 h"
  end

  test "an answer that was not expected gives its status" do
    assert said(returned(FetchCorpusFile, {:error, {:unexpected, 503, "busy"}})) =~
             "Answered 503"
  end

  test "an exception gives its message and its name, without the trace" do
    error = "** (RuntimeError) the tool fell over\n    lib/tool.ex:1: Tool.run/1"
    assert Causes.of(error) == %{said: "the tool fell over", detail: "RuntimeError"}
  end

  test "a reason with no words of its own is given as it is" do
    assert said(returned(AnalyseInput, {:cancel, :tool_version_changed})) ==
             ":tool_version_changed"

    assert said("Interrupted") == "Interrupted"
  end

  test "a job that recorded no error says that none was" do
    assert said(nil) == "No error recorded"
  end
end
