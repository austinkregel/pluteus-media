defmodule Pluteus.Catalog.RefinementsTest do
  @moduledoc "The association refinements the series cites, and the relation each one refines."

  use Pluteus.DataCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry

  @cited [
    {"time-of-capture", "LRM-R35", "spec-05 §9.7"},
    {"time-of-publication-or-manufacture", "LRM-R35", "spec-01 §6.4"},
    {"issued-by", "LRM-R7", "spec-04 §6.4"},
    {"place-of-capture", "LRM-R33", "spec-05 §9.7"},
    {"place-within-place", "LRM-R1", "spec-05 §9.7"},
    {"arrangement-position-of-source-numbering", "LRM-R1", "spec-05 §9.2"},
    {"same-thing", "LRM-R1", "spec-01 §7.5"},
    {"extent-of", "LRM-R1", "spec-04 §6.4"},
    {"cover-art-of", "LRM-R1", "spec-04 §4.6"},
    {"lyrics-of", "LRM-R1", "spec-04 §4.6"},
    {"subtitles-of", "LRM-R1", "spec-04 §4.6"},
    {"cue-sheet-of", "LRM-R1", "spec-04 §4.6"},
    {"playlist-of", "LRM-R1", "spec-04 §4.6"},
    {"log-of", "LRM-R1", "spec-04 §4.6"},
    {"description-of", "LRM-R1", "spec-04 §4.6"},
    {"metadata-of", "LRM-R1", "spec-04 §4.6"},
    {"extra-of", "LRM-R1", "spec-04 §6.5"}
  ]

  describe "§6.3. The registry carries what the series cites, and no others" do
    test "every cited refinement is shipped, and nothing else is" do
      assert Enum.sort(Refinements.names()) == Enum.sort(Enum.map(@cited, &elem(&1, 0)))
    end

    test "each refines the relation its citation refines" do
      for {name, relation, _cited_by} <- @cited do
        assert Refinements.relation(name) == relation
      end
    end

    for {name, relation, cited_by} <- @cited do
      test "#{cited_by} cites #{name}, which refines #{relation}" do
        assert Refinements.known?(unquote(name))
        assert Refinements.relation(unquote(name)) == unquote(relation)
      end
    end

    test "§6.3 none of LRM's further candidates is carried" do
      for candidate <- ~w(
            time-of-work-conception
            time-of-work-creation
            time-of-expression-creation
            period-of-ownership
            date-of-birth
            time-of-validity
          ) do
        refute Refinements.known?(candidate)
      end
    end

    test "each refines one of the four relations §6.3 declares" do
      for refinement <- Refinements.all() do
        assert refinement["relation"] in ~w(LRM-R33 LRM-R35 LRM-R1 LRM-R7)
      end
    end

    test "both relations §6.3 makes a MUST have at least one refinement" do
      assert Refinements.of_relation("LRM-R33") != []
      assert Refinements.of_relation("LRM-R35") != []
    end
  end

  describe "§6.3. A relation is never written without one" do
    test "§6.3 an unshipped refinement raises rather than being recorded" do
      %{local: subject, seeded: object} = two_res()

      assert_raise ArgumentError, ~r/not an association refinement this release ships/, fn ->
        Catalog.associate(subject.id, object.id, "time-of-work-conception", :automatic)
      end
    end

    test "the refusal names what exists, so the caller is not left guessing" do
      %{local: subject, seeded: object} = two_res()

      message =
        assert_raise ArgumentError, fn ->
          Catalog.associate(subject.id, object.id, "invented", :automatic)
        end

      for name <- Refinements.names(), do: assert(message.message =~ name)
    end

    test "a shipped refinement is recorded" do
      %{local: subject, seeded: object} = two_res()

      assert {:ok, _association} =
               Catalog.associate(
                 subject.id,
                 object.id,
                 "time-of-publication-or-manufacture",
                 :automatic
               )
    end
  end

  describe "spec-05 §3.2. An association says which layer it belongs to" do
    test "the layer it was written in is the layer it is read back in" do
      %{local: subject, seeded: object} = two_res()

      {:ok, written} = Catalog.associate(subject.id, object.id, "place-of-capture", :local)

      assert Repo.get_by!(Association, subject_id: subject.id, object_id: object.id).provenance ==
               :local

      assert written.provenance == :local
    end

    test "one written without a layer is refused" do
      %{local: subject, seeded: object} = two_res()

      changeset =
        Association.changeset(%Association{}, %{
          subject_id: subject.id,
          object_id: object.id,
          refinement: "place-of-capture"
        })

      refute changeset.valid?
      assert {"can't be blank", _} = changeset.errors[:provenance]
    end
  end

  describe "spec-04 §4.6. Every companion kind has the refinement its link needs" do
    test "§4.6 each kind the ingest registry names resolves to a shipped refinement" do
      for kind <- Registry.companion_kinds() do
        assert Refinements.known?(Place.companion_link(kind))
      end
    end

    test "a kind no refinement is shipped for raises rather than writing an untyped link" do
      assert_raise ArgumentError, fn -> Place.companion_link("sheet_music") end
    end
  end

  describe "§17. The vocabulary lives in one place" do
    test "§17 the same-thing link resolves through the registry" do
      assert Association.same_thing() == "same-thing"
      assert Refinements.known?(Association.same_thing())
    end

    test "naming a refinement the registry has lost raises" do
      assert_raise ArgumentError, fn -> Refinements.name!("same-think") end
    end
  end

  defp two_res do
    {:ok, local} = Catalog.create_res(%{kind: :place})
    {:ok, seeded} = Catalog.create_res(%{kind: :place})

    %{local: local, seeded: seeded}
  end
end
