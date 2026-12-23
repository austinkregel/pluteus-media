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

    test "an XML document that does not parse is its line and the parser's words" do
      assert FindingWords.cause({:unparseable, 3, ~c"unexpected end of input"}) ==
               %{"line" => 3, "error" => "unexpected end of input"}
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
        {:unparseable, 1, ~c"said"},
        {:ffmpeg, 1},
        %{"detail" => "said"},
        {:status, 404},
        {:transport, :timeout},
        {:short, [expected: 2, got: 1]},
        {"file", :timeout},
        {500, %{"detail" => "said"}},
        {500, "said"},
        {:unexpected, 500, %{}},
        {:malformed, :gps_status},
        {:truncated, :jpeg_segment},
        {:unsupported_version, 5},
        {:unsupported, "compressed tag"},
        {:not_announced, "location"},
        {:failed_connect,
         [{:to_address, {~c"musicbrainz.org", 443}}, {:inet, [:inet], :nxdomain}]}
      ]

      for cause <- causes do
        assert Map.keys(FindingWords.cause(cause)) -- listed == [], "#{inspect(cause)}"
      end
    end

    test "a tag part that could not be read is recorded by the part the registry names" do
      assert FindingWords.cause({:malformed, :gps_status}) == %{"malformed_part" => "gps_status"}

      assert FindingWords.cause({:truncated, :jpeg_segment}) == %{
               "truncated_part" => "jpeg_segment"
             }

      assert FindingWords.cause({:truncated, :frame}) == %{"truncated_part" => "frame"}
    end

    test "a tag part the registry does not name is refused, not spelled from its atom" do
      assert_raise KeyError, fn -> FindingWords.cause({:malformed, :gps_latitude}) end
    end

    test "a refusal the registry does not name is refused, not spelled from its atom" do
      assert_raise KeyError, fn -> FindingWords.cause(:nobody_has_named_this) end
    end

    test "a connection that failed names its host and the error" do
      assert FindingWords.cause(
               {:failed_connect,
                [{:to_address, {~c"musicbrainz.org", 443}}, {:inet, [:inet], :econnrefused}]}
             ) == %{"host" => "musicbrainz.org:443", "error" => "connection refused"}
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
