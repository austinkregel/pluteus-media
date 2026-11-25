defmodule Pluteus.DedupTest do
  @moduledoc """
  A decision about a pair records what it moved, is made once, and is changed only by
  reversing exactly what it moved (spec-03 §8.3).

  The catalog is compared whole, table by table, before a decision and after it is
  reversed: a reversal that leaves anything behind, or puts anything back somewhere else,
  is a difference here.
  """

  use Pluteus.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Item
  alias Pluteus.Catalog.Res
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.Recycling
  alias Pluteus.Principals
  alias Pluteus.StorageFixtures

  # A song and its live performance, each placed as a work of its own with a performer
  # credited on it, a scan held under each, a print of the live one, and a compilation
  # selecting the live one: something at every level a decision moves.
  setup do
    {:ok, member} = Principals.create_principal(%{role: "member"})

    studio = song!("Iron Fist", "Motörhead")
    live = song!("Iron Fist (live)", "Motörhead, live at Hammersmith")

    {:ok, %{item: print}} = Catalog.create_item(live.manifestation, "a pressing")
    {:ok, %{expression: compilation}} = Catalog.create_work("Live hits")

    {:ok, _} =
      %Aggregation{}
      |> Aggregation.changeset(%{
        aggregating_expression_id: compilation.id,
        aggregated_expression_id: live.expression,
        arrangement: 3
      })
      |> Repo.insert()

    {:ok, pair} = Dedup.propose(studio.holding, live.holding, member.id)

    %{member: member.id, studio: studio, live: live, print: print.id, pair: pair}
  end

  defp song!(title, performer) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(title)

    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, title)

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        holding.id,
        %{
          location: StorageFixtures.stored!("song.png", StorageFixtures.png(title)),
          essence: :lossless,
          verification_interval_seconds: 90 * 86_400,
          roles: [%{role_class: :acquired, role: "original-scan"}]
        },
        "song.png"
      )

    %Credit{}
    |> Credit.changeset(%{
      work_id: work.id,
      role: :artist,
      position: 1,
      name: performer,
      provenance: :automatic
    })
    |> Repo.insert!()

    %{
      work: work.id,
      expression: expression.id,
      manifestation: manifestation.id,
      holding: holding.id,
      asset: asset.id
    }
  end

  # Everything a decision can move or recycle, as rows.
  defp catalog do
    %{
      embodiments:
        Repo.all(from e in Embodiment, select: {e.manifestation_id, e.expression_id})
        |> Enum.sort(),
      realizations: Repo.all(from e in Expression, select: {e.id, e.work_id}) |> Enum.sort(),
      holdings:
        Repo.all(from d in DigitalItem, select: {d.id, d.manifestation_id}) |> Enum.sort(),
      items: Repo.all(from i in Item, select: {i.id, i.manifestation_id}) |> Enum.sort(),
      assets: Repo.all(from a in Asset, select: {a.id, a.digital_item_id}) |> Enum.sort(),
      selections:
        Repo.all(
          from a in Aggregation,
            select: {a.aggregating_expression_id, a.aggregated_expression_id, a.arrangement}
        )
        |> Enum.sort(),
      credits:
        Repo.all(from c in Credit, select: {c.id, c.work_id, c.expression_id, c.name})
        |> Enum.sort(),
      recyclings: Repo.aggregate(Recycling, :count)
    }
  end

  describe "§8.3. A decision is reversed exactly" do
    for level <- ~w(same_holding same_manifestation same_expression same_work)a do
      test "#{level}, taken back as distinct, leaves the catalog as it was", context do
        before = catalog()

        {:ok, decided} =
          Dedup.decide(context.pair.id, unquote(level), context.member,
            kept: context.studio.holding
          )

        refute catalog() == before
        assert decided.moved["recycled"] != []

        assert {:ok, %{decision: :distinct, moved: nil}} =
                 Dedup.redecide(context.pair.id, :distinct, context.member)

        assert catalog() == before
      end
    end

    test "the one decision may be changed for another level", context do
      {:ok, _} =
        Dedup.decide(context.pair.id, :same_expression, context.member,
          kept: context.studio.holding
        )

      {:ok, decided} =
        Dedup.redecide(context.pair.id, :same_work, context.member, kept: context.studio.holding)

      assert decided.decision == :same_work
      assert Repo.get!(Expression, context.live.expression).work_id == context.studio.work

      assert Catalog.expressions_in(context.live.manifestation) == [
               Repo.get!(Expression, context.live.expression)
             ]
    end
  end

  describe "§8.3. A commentary riding in a half is no part of what the pair is" do
    # spec-04 §6.5: a commentary is a work of its own embodied in the film's manifestation
    # as an augmentation. A decision reading every expression a half embodies would find
    # two and refuse, or realize the commentary under the kept work.
    setup context do
      commentaries =
        for half <- [context.studio, context.live] do
          {:ok, %{work: commentary}} =
            Catalog.create_work_embodied_in(half.manifestation, %{
              nomen_string: "Commentary",
              provenance: :automatic
            })

          commentary.id
        end

      %{commentaries: commentaries}
    end

    for level <- ~w(same_expression same_work)a do
      test "#{level} is decided, and each commentary stays a work of its own", context do
        before = catalog()

        assert {:ok, _decided} =
                 Dedup.decide(context.pair.id, unquote(level), context.member,
                   kept: context.studio.holding
                 )

        for commentary <- context.commentaries do
          assert [%Expression{work_id: ^commentary}] = Catalog.expressions_of(commentary)
          assert Lifecycle.live_among([commentary]) == MapSet.new([commentary])
        end

        {:ok, _} = Dedup.redecide(context.pair.id, :distinct, context.member)
        assert catalog() == before
      end
    end
  end

  describe "§8.3. A member's same work keeps each performance's performer" do
    test "the work it leaves credited its performer, and the performance still does", context do
      {:ok, decided} =
        Dedup.decide(context.pair.id, :same_work, context.member, kept: context.studio.holding)

      assert {:recycled, _, _} = Lifecycle.state(context.live.work)

      assert [%Credit{name: "Motörhead, live at Hammersmith", work_id: nil}] =
               Repo.all(from c in Credit, where: c.expression_id == ^context.live.expression)

      assert [_carried] = decided.moved["carried"]

      {:ok, _} = Dedup.redecide(context.pair.id, :distinct, context.member)

      assert Repo.all(from c in Credit, where: c.expression_id == ^context.live.expression) == []
    end
  end

  describe "§8.3. A pair is decided once" do
    test "a second decision is refused and moves nothing", context do
      {:ok, _} = Dedup.decide(context.pair.id, :distinct, context.member)
      before = catalog()

      assert Dedup.decide(context.pair.id, :same_work, context.member,
               kept: context.studio.holding
             ) == {:error, {:already_decided, :distinct}}

      assert catalog() == before
    end

    test "a pair nobody decided has no decision to change", context do
      assert Dedup.redecide(context.pair.id, :distinct, context.member) ==
               {:error, :not_decided}
    end
  end

  describe "§8.3. Whoever decides names the survivor" do
    test "the half named is the one kept, whichever was minted first", context do
      {:ok, _} =
        Dedup.decide(context.pair.id, :same_work, context.member, kept: context.live.holding)

      assert {:live, _} = Lifecycle.state(context.live.work)
      assert {:recycled, _, _} = Lifecycle.state(context.studio.work)
      assert Repo.get!(Expression, context.studio.expression).work_id == context.live.work
    end

    test "a level of sameness naming no survivor, or one outside the pair, is refused",
         context do
      assert Dedup.decide(context.pair.id, :same_work, context.member) ==
               {:error, :names_no_survivor}

      assert Dedup.decide(context.pair.id, :same_work, context.member, kept: context.print) ==
               {:error, {:not_in_pair, context.print}}

      assert Repo.get!(Candidate, context.pair.id).decision == nil
    end
  end

  describe "§8.3. What a decision would do is said before it is done" do
    for level <- ~w(same_holding same_manifestation same_expression same_work)a do
      test "#{level}: the plan names what deciding then does, and changes nothing", context do
        before = catalog()

        {:ok, plan} =
          Dedup.plan(context.pair.id, unquote(level), context.member,
            kept: context.studio.holding
          )

        assert catalog() == before
        assert Repo.get!(Candidate, context.pair.id).decision == nil

        {:ok, decided} =
          Dedup.decide(context.pair.id, unquote(level), context.member,
            kept: context.studio.holding
          )

        binned =
          Repo.all(
            from r in Recycling,
              where: r.id in ^decided.moved["recycled"],
              order_by: r.root_id,
              select: r.root_id
          )

        moved =
          case decided.moved do
            %{"carried" => carried} = moved ->
              Map.put(
                moved,
                "carried",
                for c <- Repo.all(from c in Credit, where: c.id in ^carried) do
                  %{"expression" => c.expression_id, "name" => c.name, "role" => c.role}
                end
              )

            moved ->
              moved
          end

        going =
          for recycling <- decided.moved["recycled"],
              res <- Lifecycle.contents(recycling),
              do: %{"id" => res, "kind" => Repo.get!(Res, res).kind}

        assert plan == %{
                 "kept" => decided.moved["kept"],
                 "binned" => binned,
                 "going" => Enum.sort_by(going, & &1["id"]),
                 "moved" => Map.delete(moved, "recycled")
               }
      end
    end

    test "what goes holds each root and everything that went with it", context do
      {:ok, plan} =
        Dedup.plan(context.pair.id, :same_holding, context.member, kept: context.live.holding)

      going = Map.new(plan["going"], &{&1["id"], &1["kind"]})

      assert going[context.studio.holding] == :digital_item
      assert going[context.studio.manifestation] == :manifestation
      assert going[context.studio.work] == :work
      assert going[context.studio.expression] == :expression
      assert context.studio.expression not in plan["binned"]
    end

    test "a decided pair is planned as changing its decision would change it", context do
      {:ok, _} =
        Dedup.decide(context.pair.id, :same_expression, context.member,
          kept: context.studio.holding
        )

      before = catalog()

      {:ok, plan} =
        Dedup.plan(context.pair.id, :same_work, context.member, kept: context.studio.holding)

      assert catalog() == before
      assert Repo.get!(Candidate, context.pair.id).decision == :same_expression

      {:ok, changed} =
        Dedup.redecide(context.pair.id, :same_work, context.member, kept: context.studio.holding)

      assert plan["kept"] == changed.moved["kept"]
      assert plan["moved"]["expressions"] == changed.moved["expressions"]
    end

    test "a level the pair does not admit is refused with the reason deciding gives", context do
      {:ok, %{digital_item: copy}} =
        Catalog.create_digital_item(context.studio.manifestation, "a copy")

      {:ok, pair} = Dedup.propose(copy.id, context.studio.holding, context.member)

      assert Dedup.plan(pair.id, :same_manifestation, context.member,
               kept: context.studio.holding
             ) == {:error, :already_one_manifestation}
    end
  end

  describe "[spec-10] §16.1. The pairs nobody has decided" do
    test "are listed and counted until one is decided", context do
      assert Enum.map(Dedup.undecided(), & &1.id) == [context.pair.id]
      assert Dedup.undecided_count() == 1

      {:ok, _} = Dedup.decide(context.pair.id, :distinct, context.member)

      assert Dedup.undecided() == []
      assert Dedup.undecided_count() == 0
    end
  end
end
