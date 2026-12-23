defmodule PluteusWeb.FindingFactsTest do
  @moduledoc "What a finding records about its cause is said under the registry's labels."

  use ExUnit.Case, async: true

  alias Pluteus.Ingest.Finding
  alias Pluteus.Registry
  alias PluteusWeb.FindingFacts

  test "each detail key is listed once in the registry" do
    listed = Enum.flat_map(Registry.read("findings")["detail"], & &1["keys"])

    assert listed -- Enum.uniq(listed) == []
  end

  test "a key the registry does not list is refused rather than dropped or shown raw" do
    finding = %Finding{kind: "text_is_not_utf8", detail: %{"unheard_of" => 1}}

    assert_raise ArgumentError, ~r/unheard_of, which the findings registry does not list/, fn ->
      FindingFacts.facts(finding)
    end
  end

  test "a finding of a kind nobody has worded is refused" do
    assert_raise ArgumentError, ~r/does not say/, fn ->
      FindingFacts.facts(%Finding{kind: "nobody_has_worded_this", detail: %{}})
    end
  end

  test "a measurement is said in figures under its label" do
    finding = %Finding{kind: "text_is_not_utf8", detail: %{size: 20_480, invalid_at: 4_812}}

    assert FindingFacts.facts(finding) == [
             {"Size", "20,480 bytes"},
             {"Invalid UTF-8 at byte", "4,812"}
           ]
  end

  test "a tool's own words are said as it said them, under the tool's name" do
    finding = %Finding{
      kind: "text_reader_failed",
      detail: %{command: "pdftotext", status: 1, output: "Syntax Error: Couldn't read xref\n"}
    }

    assert FindingFacts.facts(finding) == [
             {"Tool", "pdftotext"},
             {"Exit status", "1"},
             {"Output", "Syntax Error: Couldn't read xref"}
           ]
  end

  test "identifiers internal to the catalogue are not shown" do
    finding = %Finding{
      kind: "derivative_not_generated",
      detail: %{subject: Ecto.UUID.generate(), profile: "thumb-320", ordinal: 0, status: 1}
    }

    assert FindingFacts.facts(finding) == [{"Exit status", "1"}]
  end

  test "a reason recorded as words is said as it was recorded" do
    finding = %Finding{kind: "analysis_failed", detail: %{"reason" => "the sidecar is down"}}

    assert FindingFacts.facts(finding) == [{"Reason", "the sidecar is down"}]
  end

  test "a crash is said by its exception's message, without its trace" do
    finding = %Finding{
      kind: "crashed",
      detail: %{"exception" => "** (KeyError) key :a not found\n    (elixir) map.ex:1\n"}
    }

    assert FindingFacts.facts(finding) == [{"Error", "(KeyError) key :a not found"}]
  end

  test "a detail recorded empty says nothing" do
    assert FindingFacts.facts(%Finding{kind: "text_is_not_utf8", detail: %{}}) == []
  end
end
