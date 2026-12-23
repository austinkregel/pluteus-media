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

  test "a refusal recorded as words is said as it was recorded" do
    finding = %Finding{kind: "analysis_failed", detail: %{"refusal" => "the sidecar is down"}}

    assert FindingFacts.facts(finding) == [{"Reason", "the sidecar is down"}]
  end

  test "a crash is said by its exception's message, without its trace" do
    finding = %Finding{
      kind: "crashed",
      detail: %{"exception" => "** (KeyError) key :a not found\n    (elixir) map.ex:1\n"}
    }

    assert FindingFacts.facts(finding) == [{"Error", "(KeyError) key :a not found"}]
  end

  test "a format is said by its name, not its PRONOM identifier" do
    finding = %Finding{kind: "category_undecided", detail: %{"format" => "fmt/43"}}

    assert FindingFacts.facts(finding) == [{"Format", "JPEG"}]
  end

  test "a format named by the bytes is said by that name alone" do
    finding = %Finding{
      kind: "unclassifiable",
      detail: %{
        "format" => "fmt/471",
        "bytes" => %{
          "format" => "Hypertext Markup Language",
          "size" => 2_048,
          "empty" => 0,
          "begins" => "3c21",
          "data_from" => 0,
          "data_to" => 2_048
        }
      }
    }

    assert {"Format", "Hypertext Markup Language"} in FindingFacts.facts(finding)
    refute Enum.any?(FindingFacts.facts(finding), fn {_label, said} -> said =~ "fmt/" end)
  end

  test "a format with no name is refused rather than shown as its identifier" do
    finding = %Finding{kind: "category_undecided", detail: %{"format" => "fmt/999999"}}

    assert_raise KeyError, fn -> FindingFacts.facts(finding) end
  end

  test "a media class is said by its name" do
    for {class, said} <- [
          {"image", "Picture"},
          {"audio", "Sound"},
          {:companion, "Companion file"}
        ] do
      finding = %Finding{kind: "text_not_extractable", detail: %{"class" => class}}

      assert FindingFacts.facts(finding) == [{"Media", said}]
    end
  end

  test "a media class with no name is refused" do
    finding = %Finding{kind: "category_undecided", detail: %{"media_class" => "hologram"}}

    assert_raise KeyError, fn -> FindingFacts.facts(finding) end
  end

  test "an IMDb title type is said by its name" do
    finding = %Finding{
      kind: "identifier_level_disagrees",
      detail: %{"scheme" => "imdb_title", "value" => "tt0000001", "type" => "tvEpisode"}
    }

    assert {"IMDb type", "TV episode"} in FindingFacts.facts(finding)
  end

  test "a tag part that could not be read is said by its name" do
    malformed = %Finding{kind: "position_unreadable", detail: %{"malformed_part" => "gps_status"}}

    truncated = %Finding{
      kind: "position_unreadable",
      detail: %{"truncated_part" => "jpeg_segment"}
    }

    assert FindingFacts.facts(malformed) == [{"Malformed", "GPS status"}]
    assert FindingFacts.facts(truncated) == [{"Cut short", "JPEG segment"}]
  end

  test "a subtitle script that could not be read is said by its line and what it lacks" do
    missing = %Finding{
      kind: "subtitles_not_understood",
      detail: %{"missing" => "time", "line" => 14}
    }

    untimed = %Finding{kind: "subtitles_not_understood", detail: %{"not_a_time" => "soon"}}

    assert FindingFacts.facts(missing) == [{"Line", "14"}, {"Missing", "Time"}]
    assert FindingFacts.facts(untimed) == [{"Not a time", "soon"}]
  end

  test "a value recorded as an atom is refused rather than shown as its name" do
    finding = %Finding{kind: "analysis_failed", detail: %{"refusal" => :no_such_thing}}

    assert_raise FunctionClauseError, fn -> FindingFacts.facts(finding) end
  end

  test "a registry label is read by its key" do
    assert FindingFacts.label!("error") == "Error"
    assert_raise ArgumentError, fn -> FindingFacts.label!("unheard_of") end
  end

  test "a detail recorded empty says nothing" do
    assert FindingFacts.facts(%Finding{kind: "text_is_not_utf8", detail: %{}}) == []
  end
end
