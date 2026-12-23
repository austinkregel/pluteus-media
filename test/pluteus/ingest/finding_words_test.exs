defmodule Pluteus.Ingest.FindingWordsTest do
  @moduledoc "Every kind of finding is said in words a person reads, and one nobody worded is refused."

  use Pluteus.DataCase, async: true

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Registry

  @stages Ecto.Enum.values(Finding, :stage)

  test "every kind says its title, step and what happened, and any attempt or remedy it names, at every stage" do
    for kind <- FindingWords.kinds(),
        stage <- stages_of(kind) do
      words = FindingWords.of(%Finding{kind: kind, stage: stage})

      for part <- [:title, :step, :happened] do
        said = Map.fetch!(words, part)
        assert is_binary(said) and String.trim(said) != "", "#{kind} says no #{part}"
      end

      for part <- [:attempted, :remedy],
          said = Map.fetch!(words, part),
          said != nil do
        assert String.trim(said) != "", "#{kind} says an empty #{part}"
      end
    end
  end

  test "every stage a finding is recorded at is said as a step" do
    for stage <- @stages do
      step = FindingWords.step(stage)
      assert is_binary(step) and String.trim(step) != "", "#{stage} is said as no step"
    end
  end

  test "a kind said differently per stage names only stages a finding is recorded at" do
    for kind <- FindingWords.kinds(),
        {stage, _said} <- by_stage(kind) do
      assert String.to_existing_atom(stage) in @stages, "#{kind} names a stage #{stage}"
    end
  end

  test "a kind the registry does not say is refused where it is recorded" do
    assert_raise Ecto.InvalidChangesetError, ~r/findings registry does not say/, fn ->
      Ingest.record_finding(%{
        stage: :acquire,
        kind: "nobody_has_worded_this",
        permanent: true,
        location: "a6/89/#{Ecto.UUID.generate()}"
      })
    end
  end

  test "a finding of a kind nobody has worded is not said as its raw name" do
    assert_raise ArgumentError, ~r/does not say/, fn ->
      FindingWords.of(%Finding{kind: "nobody_has_worded_this", stage: :acquire})
    end
  end

  describe "what a finding records about its cause" do
    test "each detail key is listed once in the registry" do
      listed = Enum.flat_map(Registry.read("findings")["detail"], & &1["keys"])

      assert listed -- Enum.uniq(listed) == []
    end

    test "a key the registry does not list is refused rather than dropped or shown raw" do
      finding = %Finding{kind: "text_is_not_utf8", detail: %{"unheard_of" => 1}}

      assert_raise ArgumentError, ~r/unheard_of, which the findings registry does not list/, fn ->
        FindingWords.facts(finding)
      end
    end

    test "a measurement is said in figures under its label" do
      finding = %Finding{kind: "text_is_not_utf8", detail: %{size: 20_480, invalid_at: 4_812}}

      assert FindingWords.facts(finding) == [
               {"Size", "20,480 bytes"},
               {"Invalid UTF-8 at byte", "4,812"}
             ]
    end

    test "a tool's own words are said as it said them, under the tool's name" do
      finding = %Finding{
        kind: "text_reader_failed",
        detail: %{command: "pdftotext", status: 1, output: "Syntax Error: Couldn't read xref\n"}
      }

      assert FindingWords.facts(finding) == [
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

      assert FindingWords.facts(finding) == [{"Exit status", "1"}]
    end

    test "a file error recorded as an Elixir atom is said as its message" do
      finding = %Finding{kind: "library_file_unreadable", detail: %{"reason" => ":eacces"}}

      assert FindingWords.facts(finding) == [{"Error", "permission denied"}]
    end

    test "a tool's refusal recorded as an Elixir term is said as the tool's words" do
      finding = %Finding{
        kind: "source_unprobeable",
        detail: %{"reason" => ~s|{:ffprobe, 1, "Invalid data found when processing input"}|}
      }

      assert FindingWords.facts(finding) == [
               {"Tool", "ffprobe"},
               {"Exit status", "1"},
               {"Output", "Invalid data found when processing input"}
             ]
    end

    test "an exception recorded as an Elixir string is said as its message, without its trace" do
      exception = "** (RuntimeError) the tool fell over\n    (pluteus 0.1.0) lib/x.ex:1: X.y/0\n"
      finding = %Finding{kind: "crashed", detail: %{"reason" => inspect(exception)}}

      assert FindingWords.facts(finding) == [{"Reason", "(RuntimeError) the tool fell over"}]
    end

    test "a recorded reason that is not an Elixir term is said as it was recorded" do
      finding = %Finding{kind: "analysis_failed", detail: %{"reason" => "the sidecar is down"}}

      assert FindingWords.facts(finding) == [{"Reason", "the sidecar is down"}]
    end

    test "a crash is said by its exception's message" do
      finding = %Finding{
        kind: "crashed",
        detail: %{"exception" => "** (KeyError) key :a not found\n    (elixir) map.ex:1\n"}
      }

      assert FindingWords.facts(finding) == [{"Error", "(KeyError) key :a not found"}]
    end

    test "a detail recorded empty says nothing" do
      assert FindingWords.facts(%Finding{kind: "text_is_not_utf8", detail: %{}}) == []
    end
  end

  describe "a cause recorded as readable fields" do
    test "a file error is its message" do
      assert FindingWords.cause(:enospc) == %{"error" => "no space left on device"}
    end

    test "ffprobe's refusal keeps its exit status and its words" do
      assert FindingWords.cause({:ffprobe, 1, "moov atom not found"}) ==
               %{"tool" => "ffprobe", "status" => 1, "output" => "moov atom not found"}
    end

    test "an entry larger than its limit says the limit" do
      assert FindingWords.cause({:too_long, 1_024}) == %{"larger_than" => 1_024}
    end

    test "an archive entry's refusal names the entry" do
      assert FindingWords.cause({:unreadable, "OEBPS/content.opf", {:timed_out, 5_000}}) ==
               %{"entry" => "OEBPS/content.opf", "timed_out_after_ms" => 5_000}
    end

    test "an XML parser's fatal error is its line and its words" do
      fatal = {:fatal_error, {~c"/app", [], 3}, ~c"unexpected end of input", [], {[], nil}}

      assert FindingWords.cause(fatal) == %{"line" => 3, "error" => "unexpected end of input"}
      assert FindingWords.cause({:unparseable, inspect(fatal)}) == FindingWords.cause(fatal)
    end

    test "a measuring tool's refusal is its own words" do
      assert FindingWords.cause(%{"detail" => %{"undecodable" => "no samples decoded"}}) ==
               %{"output" => "no samples decoded"}
    end

    test "a download that stopped names its file and the HTTP status" do
      assert FindingWords.cause({"mbdump.tar.bz2", {:status, 503}}) ==
               %{"file" => "mbdump.tar.bz2", "http_status" => 503}
    end

    test "every key a cause records is one the registry lists" do
      listed = Enum.flat_map(Registry.read("findings")["detail"], & &1["keys"])

      causes = [
        :enoent,
        :no_samples_decoded,
        {:ffprobe, 1, ""},
        {:siegfried, 1, ""},
        {:siegfried, "errors"},
        {:unreadable, 1, ""},
        {:unreadable, "entry", :eacces},
        {:document_unreadable, "entry", {:too_many, 10}},
        {:timed_out, 1},
        {:too_long, 1},
        {:too_many, 1},
        {:names_outside_itself, ["http://example.org/x.dtd"]},
        {:fatal_error, {~c"", [], 1}, ~c"said", [], nil},
        {:unparseable, "not a term"},
        {:ffmpeg, 1},
        %{"detail" => "said"},
        {:status, 404},
        {:transport, :timeout},
        {:short, [expected: 2, got: 1]},
        {"file", :timeout},
        {500, %{"detail" => "said"}},
        {500, "said"},
        {:unexpected, 500, %{}},
        {:malformed, :gps_latitude}
      ]

      for cause <- causes do
        assert Map.keys(FindingWords.cause(cause)) -- listed == [], "#{inspect(cause)}"
      end
    end
  end

  defp by_stage(kind) do
    said = Registry.read("findings")["of_kind"][kind]

    for part <- ["happened", "remedy"],
        %{} = by_stage <- [said[part]],
        entry <- by_stage,
        do: entry
  end

  defp stages_of(kind) do
    case by_stage(kind) do
      [] -> [:acquire]
      by_stage -> by_stage |> Enum.map(&String.to_existing_atom(elem(&1, 0))) |> Enum.uniq()
    end
  end
end
