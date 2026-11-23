defmodule Pluteus.Listening.CorrectionsTest do
  @moduledoc """
  A reading's name, credits, publisher and date corrected where they are shown ([spec-10]
  §15.1, §15.4): the household's value outranks the tags', the tags' stay recorded, and
  putting a field back leaves the tags' in force.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Search
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Listening.Corrections
  alias Pluteus.Listening.Facts
  alias Pluteus.Principals
  alias Pluteus.Representation
  alias Pluteus.Representation.ComposedName

  @t0 ~U[2026-09-18 12:00:00.000000Z]
  @profile %Profile{}

  setup do
    _system = Principals.system!()
    inbox = inbox!()

    drop!(
      inbox,
      "#{unique_prefix()}/earthsea.m4b",
      reading(
        tags: %{
          "artist" => "Ursula K. Le Guin",
          "composer" => "Rob Inglis",
          "publisher" => "Recorded Books",
          "date" => "1968"
        }
      )
    )

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    digital_item = id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id)
    borne = Repo.get!(DigitalItem, digital_item).manifestation_id

    %{work: Catalog.work_of(borne), borne: borne}
  end

  defp facts(%{work: work, borne: borne, actor: actor}),
    do: Facts.of(work, borne, actor.id, nil, @profile)

  defp role(facts, role) do
    facts.credits
    |> Enum.find(%{agents: []}, &(&1.role == role))
    |> Map.fetch!(:agents)
    |> Enum.map(& &1.name)
  end

  defp agent(facts, role),
    do: facts.credits |> Enum.find(&(&1.role == role)) |> Map.fetch!(:agents) |> hd()

  describe "§15.1. A correction outranks the tags, which stay recorded" do
    test "who wrote it is as the household says",
         %{work: work, borne: borne, actor: actor} = context do
      assert {:ok, [:author]} =
               Corrections.record(actor.id, work, borne, %{
                 author: [%{id: nil, name: "U. K. Le Guin"}]
               })

      assert role(facts(context), :author) == ["U. K. Le Guin"]
      assert role(facts(context), :narrator) == ["Rob Inglis"]

      assert [%{provenance: :automatic, name: "Ursula K. Le Guin"}] =
               Repo.all(
                 from c in Credit, where: c.work_id == ^work and c.provenance == :automatic
               )

      assert %{author: %DateTime{}} = Corrections.corrected(work, borne)
    end

    test "someone taken off is no longer listed or found as having written it",
         %{work: work, borne: borne, actor: actor} do
      assert work in Repo.all(Search.works("Ursula K", @profile))

      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{author: [%{id: nil, name: "U. K. Le Guin"}]})

      listed =
        Repo.all(
          from c in subquery(Entries.creditors()), where: c.res_id == ^work, select: c.value
        )

      names = Resolution.resolve_many(listed, @profile)
      assert Enum.map(listed, &names[&1].nomen_string) == ["U. K. Le Guin"]

      refute work in Repo.all(Search.works("Ursula K", @profile))
      assert work in Repo.all(Search.works("U. K. Le", @profile))
    end

    test "someone taken off no longer made it, to the catalog or to a client",
         %{work: work, borne: borne, actor: actor} = context do
      tags_author = agent(facts(context), :author)

      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{author: [%{id: nil, name: "U. K. Le Guin"}]})

      household_author = agent(facts(context), :author)

      assert Catalog.creators_of(work) == [household_author.id]

      work_res = Repo.get!(Res, work)
      represented = Representation.of(work_res, @profile)

      assert %{"credits" => %{"state" => "held", "value" => [%{name: "U. K. Le Guin"}]}} =
               represented["own"]

      assert ComposedName.for_one(work_res, @profile) == "An audiobook, with U. K. Le Guin."

      taken_off = Representation.of(Repo.get!(Res, tags_author.id), @profile)
      refute work in field_value(taken_off["related"]["created"])
      refute work in field_value(taken_off["related"]["credited_as"])

      :ok = Corrections.put_back(actor.id, work, borne, :author)

      assert Catalog.creators_of(work) == [tags_author.id]
    end

    test "someone the household names for the first time is named as the household's",
         %{work: work, borne: borne, actor: actor} = context do
      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{narrator: [%{id: nil, name: "Jenny Sterlin"}]})

      named = agent(facts(context), :narrator)

      assert [%Nomen{provenance: :local}] =
               Repo.all(from n in Nomen, where: n.res_id == ^named.id)
    end

    test "who read it is credited on the reading, not the text", %{
      work: work,
      borne: borne,
      actor: actor
    } do
      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{narrator: [%{id: nil, name: "Jenny Sterlin"}]})

      assert Repo.all(from c in Credit, where: c.work_id == ^work and c.role == :narrator) == []
    end

    test "a publisher named here outranks the one the tags name",
         %{work: work, borne: borne, actor: actor} = context do
      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{issuer: [%{id: nil, name: "Atheneum"}]})

      assert Enum.map(facts(context).issuers, & &1.name) == ["Atheneum"]
    end

    test "a date given here dates it wherever it is read", %{
      work: work,
      borne: borne,
      actor: actor
    } do
      {:ok, _} = Corrections.record(actor.id, work, borne, %{issued: "1968-11"})

      assert Corrections.date(work) == "1968-11"

      assert Repo.all(
               from d in subquery(Entries.dates()), where: d.res_id == ^work, select: d.value
             ) == ["1968-11"]
    end

    test "a second name replaces the first rather than losing to it",
         %{work: work, borne: borne, actor: actor} do
      {:ok, _} = Corrections.record(actor.id, work, borne, %{name: "Earthsea"})
      {:ok, _} = Corrections.record(actor.id, work, borne, %{name: "A Wizard of Earthsea, read"})

      assert Resolution.resolve_many([work], @profile)[work].nomen_string ==
               "A Wizard of Earthsea, read"
    end
  end

  describe "§15.2. What says what the tags say records nothing" do
    test "the people the tags name, chosen again, are not recorded beside them",
         %{work: work, borne: borne, actor: actor} = context do
      written = agent(facts(context), :author)

      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{
          author: [%{id: written.id, name: written.name}]
        })

      assert Repo.all(from c in Credit, where: c.work_id == ^work and c.provenance == :local) ==
               []

      refute Map.has_key?(Corrections.corrected(work, borne), :author)
    end

    test "the date the tags state, given again, is not recorded", %{
      work: work,
      borne: borne,
      actor: actor
    } do
      {:ok, _} = Corrections.record(actor.id, work, borne, %{issued: "1968"})

      assert Corrections.corrected(work, borne) == %{}
    end
  end

  describe "§15.4. Putting a field back leaves the tags' value in force" do
    test "each field goes back on its own", %{work: work, borne: borne, actor: actor} = context do
      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{
          author: [%{id: nil, name: "U. K. Le Guin"}],
          issued: "1968-11",
          name: "Earthsea"
        })

      :ok = Corrections.put_back(actor.id, work, borne, :author)

      assert role(facts(context), :author) == ["Ursula K. Le Guin"]
      assert Map.keys(Corrections.corrected(work, borne)) |> Enum.sort() == [:issued, :name]

      :ok = Corrections.put_back(actor.id, work, borne, :name)

      assert Resolution.resolve_many([work], @profile)[work].nomen_string ==
               "A Wizard of Earthsea"

      assert [withdrawn] =
               Repo.all(from n in Nomen, where: n.res_id == ^work and n.provenance == :local)

      assert {:recycled, _, _} = Lifecycle.state(withdrawn.id)
    end
  end

  describe "What a correction may not say" do
    test "each refusal is said beside its field, and nothing is written",
         %{work: work, borne: borne, actor: actor} do
      assert {:error, refused} =
               Corrections.record(actor.id, work, borne, %{
                 author: [],
                 issued: "June 1968",
                 name: "  ",
                 narrator: [%{id: nil, name: "Jenny Sterlin"}]
               })

      assert Map.keys(refused) |> Enum.sort() == [:author, :issued, :name]
      assert Corrections.corrected(work, borne) == %{}
    end

    test "a date is a year, a month or a day" do
      for good <- ~w(1968 1968-11 1968-11-30), do: assert(Corrections.date?(good), good)

      for bad <- ~w(68 1968-13 1968-02-30 1968/11 November),
          do: refute(Corrections.date?(bad), bad)
    end
  end

  describe "Who is known already" do
    test "an agent is found by any part of its name, with how much it is credited on" do
      assert [%{name: "Ursula K. Le Guin", holdings: 1}] =
               Corrections.known(:credited, "guin", @profile)

      assert [%{name: "Recorded Books", holdings: 1}] =
               Corrections.known(:issuer, "record", @profile)

      assert Corrections.known(:credited, "  ", @profile) == []
    end

    test "a holding counts for whoever it is credited to or published by as corrected",
         %{work: work, borne: borne, actor: actor} do
      {:ok, _} =
        Corrections.record(actor.id, work, borne, %{
          author: [%{id: nil, name: "U. K. Le Guin"}],
          issuer: [%{id: nil, name: "Recorded Books Audio"}]
        })

      assert [%{name: "U. K. Le Guin", holdings: 1}, %{name: "Ursula K. Le Guin", holdings: 0}] =
               Corrections.known(:credited, "guin", @profile)

      assert [
               %{name: "Recorded Books Audio", holdings: 1},
               %{name: "Recorded Books", holdings: 0}
             ] =
               Corrections.known(:issuer, "record", @profile)
    end
  end

  defp field_value(%{"state" => "held", "value" => value}), do: value
  defp field_value(%{"state" => _absent}), do: []
end
