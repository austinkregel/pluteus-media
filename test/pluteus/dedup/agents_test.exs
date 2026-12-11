defmodule Pluteus.Dedup.AgentsTest do
  @moduledoc """
  Two records of one agent decided to be one (spec-03 §8.3's *same agent*), what that
  refuses, and the records an identical name joins (spec-05 §10).

  The records are made the way placement makes them, from the credits a file carries, so
  each one is keyed as placement keys it and the decision has to keep the next file
  arriving under the one kept.
  """

  use Pluteus.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.WorkCreator
  alias Pluteus.Consumption
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.ArtistKey
  alias Pluteus.Ingest.Credits
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Sources
  alias Pluteus.Principals

  @identified "ae1b47d5-5128-431c-9d30-e08fd90e0767"
  @household %Profile{language: nil, assigner_id: nil}

  setup do
    {:ok, member} = Principals.create_principal(%{role: "member"})
    {:ok, other_member} = Principals.create_principal(%{role: "member"})

    %{member: member.id, other_member: other_member.id}
  end

  describe "§8.3. Same agent: every reference moves to the one kept" do
    setup %{member: member, other_member: other_member} do
      identified_work =
        credited("In Keeping Secrets of Silent Earth: 3", "Coheed and Cambria", @identified)

      named_work = credited("Good Apollo", "Coheed & Cambria", nil)

      # Both credited on one work: a creator row each, which the decision makes one.
      both = credited("The Second Stage Turbine Blade", "Coheed and Cambria", @identified)
      Credits.record({:work, both}, :artist, [{"Coheed & Cambria", nil}])

      kept = Credits.artist_for("Coheed and Cambria", @identified).id
      other = Credits.artist_for("Coheed & Cambria", nil).id

      # One principal starred both, and another only the record that goes.
      {:ok, _} = Consumption.star(member, kept)
      {:ok, _} = Consumption.star(member, other)
      {:ok, _} = Consumption.star(other_member, other)

      {:ok, pair} = Dedup.propose(kept, other, member)

      %{
        kept: kept,
        other: other,
        pair: pair,
        identified_work: identified_work,
        named_work: named_work,
        both: both
      }
    end

    test "the credits, the creators, the key and the stars are the kept record's", ctx do
      {:ok, decided} = Dedup.decide(ctx.pair.id, :same_agent, ctx.member, kept: ctx.kept)

      assert decided.decision == :same_agent
      assert Repo.all(from c in Credit, where: c.agent_id == ^ctx.other) == []
      assert creators(ctx.both) == [ctx.kept]
      assert creators(ctx.named_work) == [ctx.kept]

      # The next file carrying the other key arrives under the one kept, not a new artist.
      assert Repo.get!(ArtistKey, "name:Coheed & Cambria").artist_id == ctx.kept
      assert Credits.artist_for("Coheed & Cambria", nil).id == ctx.kept

      assert starred(ctx.member) == [ctx.kept]
      assert starred(ctx.other_member) == [ctx.kept]

      assert {:recycled, _res, _recycling} = Lifecycle.state(ctx.other)
    end

    test "the kept record keeps its name and carries the other's beside it", ctx do
      {:ok, _decided} = Dedup.decide(ctx.pair.id, :same_agent, ctx.member, kept: ctx.kept)

      assert Resolution.resolve(ctx.kept, @household).nomen_string == "Coheed and Cambria"
      assert "Coheed & Cambria" in names(ctx.kept)
    end

    test "undoing it puts back exactly what it moved", ctx do
      before = snapshot(ctx)

      {:ok, _decided} = Dedup.decide(ctx.pair.id, :same_agent, ctx.member, kept: ctx.kept)
      {:ok, undone} = Dedup.redecide(ctx.pair.id, :distinct, ctx.member)

      assert undone.decision == :distinct
      assert {:live, _res} = Lifecycle.state(ctx.other)
      assert snapshot(ctx) == before
    end

    test "deciding it again after undoing it moves the same again", ctx do
      {:ok, _decided} = Dedup.decide(ctx.pair.id, :same_agent, ctx.member, kept: ctx.kept)
      {:ok, _undone} = Dedup.redecide(ctx.pair.id, :distinct, ctx.member)
      {:ok, _again} = Dedup.redecide(ctx.pair.id, :same_agent, ctx.member, kept: ctx.kept)

      assert creators(ctx.both) == [ctx.kept]
      assert {:recycled, _res, _recycling} = Lifecycle.state(ctx.other)
    end
  end

  describe "§8.3. Same agent: what it moves where two rows would become one" do
    test "an association the two shared stands once, and comes back twice", %{member: member} do
      kept = Credits.artist_for("Saves the Day", @identified).id
      other = Credits.artist_for("Saves The Day", nil).id
      release = edition("Through Being Cool")

      {:ok, _} = Catalog.associate(release, kept, "issued-by", :automatic)
      {:ok, _} = Catalog.associate(release, other, "issued-by", :automatic)

      {:ok, pair} = Dedup.propose(kept, other, member)
      {:ok, _decided} = Dedup.decide(pair.id, :same_agent, member, kept: kept)

      assert issuers(release) == [kept]

      {:ok, _undone} = Dedup.redecide(pair.id, :distinct, member)

      assert Enum.sort(issuers(release)) == Enum.sort([kept, other])
    end

    test "a name the household gave the other does not take over the kept one's", %{
      member: member
    } do
      kept = Credits.artist_for("Thursday", @identified).id
      other = Credits.artist_for("thursday", nil).id
      {:ok, _} = Catalog.name_for_household(other, "Thursday (NJ)", member)

      {:ok, pair} = Dedup.propose(kept, other, member)
      {:ok, _decided} = Dedup.decide(pair.id, :same_agent, member, kept: kept)

      assert Resolution.resolve(kept, @household).nomen_string == "Thursday"
      assert "Thursday (NJ)" in names(kept)

      {:ok, _undone} = Dedup.redecide(pair.id, :distinct, member)

      assert names(kept) |> Enum.sort() == ["Thursday", @identified]
    end
  end

  describe "§8.3. Same agent: what it refuses" do
    test "two records a source identifies as two agents", %{member: member} do
      one = Credits.artist_for("Converge", @identified).id
      two = Credits.artist_for("Converge", "2e0ef12a-3b6f-4d1b-9e64-2a5c8d0a1f00").id

      assert Dedup.propose(one, two, member) ==
               {:error, {:identified_as_two, "musicbrainz_artist"}}
    end

    test "a person and a group", %{member: member} do
      person = Credits.artist_for("Claudio Sanchez", nil).id
      group = Credits.artist_for("The Prize Fighter Inferno", nil).id
      {:ok, _} = Catalog.narrow(person, :person)
      {:ok, _} = Catalog.narrow(group, :collective_agent)

      assert Dedup.propose(person, group, member) == {:error, :kinds_differ}
    end

    test "keeping a record known only as an artist over one known to be a group", %{
      member: member
    } do
      group = Credits.artist_for("Coheed and Cambria", @identified).id
      artist = Credits.artist_for("Coheed & Cambria", nil).id
      {:ok, _} = Catalog.narrow(group, :collective_agent)

      {:ok, pair} = Dedup.propose(group, artist, member)

      assert Dedup.decide(pair.id, :same_agent, member, kept: artist) ==
               {:error, :kept_is_less_specific}

      assert {:ok, _decided} = Dedup.decide(pair.id, :same_agent, member, kept: group)
    end

    test "recycling a matching source", %{member: member} do
      source = Sources.agent!("musicbrainz")

      {:ok, %{res: group}} =
        Catalog.create_named_res(:collective_agent, %{
          nomen_string: "MetaBrainz",
          provenance: :local
        })

      {:ok, pair} = Dedup.propose(group.id, source, member)

      assert Dedup.decide(pair.id, :same_agent, member, kept: group.id) ==
               {:error, :other_is_a_source}
    end

    test "a pair of an agent and a holding", %{member: member} do
      agent = Credits.artist_for("Brand New", nil).id
      release = edition("Deja Entendu")

      assert {:error, {:not_an_agent, _}} = Dedup.propose(agent, release, member)
    end
  end

  describe "spec-05 §10. An identified record and one known by name alone, of one name, are one" do
    test "they are joined as the System principal, keeping the identified record" do
      identified = Credits.artist_for("Coheed and Cambria", @identified).id
      named = Credits.artist_for("Coheed and Cambria", nil).id
      work = credited("Delirium Trigger", "Coheed and Cambria", nil)

      assert Dedup.detect() >= 1

      [left, right] = Enum.sort([identified, named])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)
      system = Principals.system!().id

      assert %Candidate{signal: :shared_name, decision: :same_agent, decided_by: ^system} = pair
      assert pair.moved["kept"] == identified
      assert {:recycled, _res, _recycling} = Lifecycle.state(named)

      assert [%Credit{agent_id: ^identified}] =
               Repo.all(from c in Credit, where: c.work_id == ^work)
    end

    test "a pair a member has said is two stays two", %{member: member} do
      identified = Credits.artist_for("Coheed and Cambria", @identified).id
      named = Credits.artist_for("Coheed and Cambria", nil).id

      Dedup.detect()
      [left, right] = Enum.sort([identified, named])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

      {:ok, _two} = Pluteus.Actor.as(member, fn -> Dedup.redecide(pair.id, :distinct, member) end)

      Dedup.detect()

      assert Repo.get!(Candidate, pair.id).decision == :distinct
      assert {:live, _res} = Lifecycle.state(named)
    end

    test "a person and a group of one name are not raised" do
      group = Credits.artist_for("Atreyu", @identified).id
      person = Credits.artist_for("Atreyu", nil).id
      {:ok, _} = Catalog.narrow(group, :collective_agent)
      {:ok, _} = Catalog.narrow(person, :person)

      Dedup.detect()

      [left, right] = Enum.sort([group, person])
      assert Repo.get_by(Candidate, left_id: left, right_id: right) == nil
    end

    test "two identified records of one name are not raised" do
      one = Credits.artist_for("Converge", @identified).id
      two = Credits.artist_for("Converge", "2e0ef12a-3b6f-4d1b-9e64-2a5c8d0a1f00").id

      Dedup.detect()

      [left, right] = Enum.sort([one, two])
      assert Repo.get_by(Candidate, left_id: left, right_id: right) == nil
    end
  end

  defp credited(title, name, musicbrainz_id) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: title, provenance: :automatic})
    :ok = Credits.record({:work, work.id}, :artist, [{name, musicbrainz_id}])
    work.id
  end

  defp edition(title) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: title, provenance: :automatic})
    [expression] = Catalog.expressions_of(work.id)
    [manifestation] = Catalog.manifestations_of(expression.id)

    manifestation.id
  end

  defp creators(work_id) do
    Repo.all(
      from c in WorkCreator,
        where: c.work_id == ^work_id,
        order_by: c.agent_id,
        select: c.agent_id
    )
  end

  defp issuers(res_id) do
    Repo.all(
      from a in Association,
        where: a.subject_id == ^res_id and a.refinement == "issued-by",
        select: a.object_id
    )
  end

  defp starred(principal_id) do
    principal_id |> Consumption.starred() |> Enum.map(& &1.res_id) |> Enum.sort()
  end

  defp names(res_id) do
    @household
    |> then(&Resolution.visible_many([res_id], &1))
    |> Map.get(res_id, [])
    |> Enum.map(& &1.nomen_string)
  end

  # Everything the decision could have moved, read the same way before and after.
  defp snapshot(ctx) do
    %{
      credits:
        Repo.all(from c in Credit, order_by: c.id, select: {c.id, c.agent_id, c.agent_kind}),
      creators:
        Repo.all(
          from c in WorkCreator,
            order_by: [c.work_id, c.agent_id],
            select: {c.work_id, c.agent_id}
        ),
      keys: Repo.all(from k in ArtistKey, order_by: k.key, select: {k.key, k.artist_id}),
      stars:
        Repo.all(
          from s in "stars",
            order_by: [s.principal_id, s.res_id],
            select: {s.principal_id, s.res_id, s.starred_at}
        ),
      kept_names: names(ctx.kept) |> Enum.sort(),
      other_names: names(ctx.other) |> Enum.sort()
    }
  end
end
