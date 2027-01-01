defmodule Pluteus.Library.HeldTwiceTest do
  @moduledoc "What scanning a library root does with files decided to be copies of one thing."

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures, only: [inbox!: 0, media!: 2]

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Dedup.Sets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount

  @moduletag :no_actor

  @t0 ~U[2026-12-27 12:00:00.000000Z]
  @settle 60

  @misfiled "Copper Tides/Season 1/101.mkv"
  @right "Copper Tides/Season 3/305.mkv"
  @second ["Copper Tides/Season 1/102.mkv", "Copper Tides/Season 3/306.mkv"]
  @added ["Copper Tides/Season 1/The Pilot.mkv", "Copper Tides/Season 1/The Harbour.mkv"]

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    path = Path.join(System.tmp_dir!(), "pluteus-twice-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(path) end)
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    root = %{name: "live-action", path: path, verification_interval_seconds: 180 * 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [root]))

    bytes = media!(:film, duration: 1)
    for relative <- [@misfiled, @right], do: filed!(root, relative, bytes)

    numbered!(root, [{"S01E01", @misfiled}, {"S03E05", @right}])

    {:ok, member} = Principals.create_principal(%{role: "member"})
    scanned!(0)
    %{root: root, member: member.id}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp numbered!(root, episodes) do
    lines =
      for {number, path} <- episodes,
          do: "Episode: #{number}: #{Path.relative_to(path, "Copper Tides")}\n"

    filed!(root, "Copper Tides/.plexmatch", "Title: Copper Tides\n#{lines}")
  end

  defp scanned!(at) do
    Adopt.pass(now: DateTime.add(@t0, at, :second), settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(@t0, at + @settle, :second), settle_seconds: @settle)
    Place.place_due(inbox!())
    Normalize.normalize_due()

    for id <- Repo.all(from a in Asset, where: is_nil(a.digest), select: a.id),
        do: {:ok, _checked} = Assets.verify(id)

    Dedup.detect()
  end

  defp acquired(path) do
    Repo.one!(from a in Acquisition, where: a.inbox_path == ^path and is_nil(a.inbox_released_at))
  end

  defp carrier(path), do: Repo.get!(DigitalItem, acquired(path).digital_item_id).manifestation_id

  defp decided!(member) do
    %{places: [%{key: key}]} = Sets.places(%Profile{})
    {:ok, place} = Sets.place(key, %Profile{})
    side = Enum.find(place.sides, &(&1.season == 3))

    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
    Repo.query!("SET CONSTRAINTS ALL DEFERRED")

    {:ok, _} = Sets.decide(key, Enum.map(place.rows, & &1.id), {:keep, side.key}, member)

    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
    Repo.query!("SET CONSTRAINTS ALL DEFERRED")
  end

  defp open_findings,
    do: for(finding <- Ingest.open_findings(), do: finding.kind)

  defp on_disk(root),
    do: for(path <- [@misfiled, @right], do: File.read!(Path.join(root.path, path)))

  test "§8.3 two files of one digest, adopted at two episodes, wait as one place" do
    assert %{counts: %{places: 1, sets: 1, copies: 2, pairs: 0}, places: [place]} =
             Sets.places(%Profile{})

    assert [1, 3] = Enum.map(place.sides, & &1.season)
    assert place.different == 1
  end

  test "§8.3 a later scan leaves both files copies of the episode kept, and raises nothing", %{
    root: root,
    member: member
  } do
    files = on_disk(root)
    kept = carrier(@right)
    decided!(member)
    before = open_findings()

    scanned!(1_000)
    scanned!(2_000)

    assert carrier(@misfiled) == kept
    assert carrier(@right) == kept
    assert Dedup.undecided() == []
    assert open_findings() == before
    assert on_disk(root) == files
  end

  test "§8.3 a file moved to another folder stays a copy of the episode kept", %{
    root: root,
    member: member
  } do
    kept = carrier(@right)
    decided!(member)

    moved = "Copper Tides/Season 3/305 again.mkv"
    File.rename!(Path.join(root.path, @misfiled), Path.join(root.path, moved))
    scanned!(1_000)

    assert carrier(moved) == kept
    assert Dedup.undecided() == []
  end

  test "§8.3 a file whose time alone changed stays a copy of the episode kept", %{
    root: root,
    member: member
  } do
    kept = carrier(@right)
    decided!(member)
    before = open_findings()

    File.touch!(Path.join(root.path, @misfiled), acquired(@misfiled).mtime + 100)
    scanned!(1_000)

    assert %{state: :placed} = acquired(@misfiled)
    assert carrier(@misfiled) == kept
    assert Dedup.undecided() == []
    assert open_findings() == before
  end

  test "§8.3 both files outlive the recycle bin's window, and nothing is raised again", %{
    root: root,
    member: member
  } do
    files = on_disk(root)
    misfiled = carrier(@misfiled)
    kept = carrier(@right)
    decided!(member)

    later = DateTime.add(DateTime.utc_now(), Lifecycle.window_days() + 1, :day)
    Actor.as(Principals.system!().id, fn -> Lifecycle.purge_expired(later) end)
    scanned!(1_000)

    assert {:purged, _, _} = Lifecycle.state(misfiled)
    assert carrier(@misfiled) == kept
    assert carrier(@right) == kept
    assert [_, _] = Catalog.digital_items_of(kept)
    assert Dedup.undecided() == []
    assert on_disk(root) == files
  end

  describe "spec-04 §4.9 an episode added where a decision cleared the place" do
    setup %{root: root, member: member} do
      second = media!(:film, duration: 2)
      for relative <- @second, do: filed!(root, relative, second)

      numbered!(root, [
        {"S01E01", @misfiled},
        {"S03E05", @right},
        {"S01E02", "Copper Tides/Season 1/102.mkv"},
        {"S03E06", "Copper Tides/Season 3/306.mkv"}
      ])

      scanned!(1_000)
      cleared = Map.new([@misfiled, hd(@second)], &{&1, carrier(&1)})
      decided!(member)

      filed!(root, "Copper Tides/Season 1/The Pilot.mkv", media!(:film, duration: 3))
      filed!(root, "Copper Tides/Season 1/The Harbour.mkv", media!(:film, duration: 4))

      numbered!(root, [
        {"S01E01", @misfiled},
        {"S03E05", @right},
        {"S01E02", "Copper Tides/Season 1/102.mkv"},
        {"S03E06", "Copper Tides/Season 3/306.mkv"},
        {"S01E01", "Copper Tides/Season 1/The Pilot.mkv"},
        {"S01E02", "Copper Tides/Season 1/The Harbour.mkv"}
      ])

      scanned!(2_000)

      %{cleared: cleared, added: Enum.map(@added, &carrier/1)}
    end

    test "is placed there, and no position is taken", %{added: [pilot, harbour]} = context do
      kept = Enum.map([@right, List.last(@second)], &carrier/1)
      [%{whole_id: series}] = Catalog.wholes_of(pilot)

      assert for(part <- Catalog.parts_of(series), do: {part.position, part.part_id}) ==
               Enum.zip([1001, 1002, 3005, 3006], [pilot, harbour | kept])

      for {path, recycled} <- context.cleared do
        assert {:recycled, _, _} = Lifecycle.state(recycled)
        assert carrier(path) in kept
      end

      refute "position_taken" in open_findings()
    end

    test "stands when a decision is undone, which is refused naming it", context do
      kept = carrier(@right)

      [pair] =
        Repo.all(
          from c in Candidate,
            where: fragment("?->>'manifestation' = ?", c.moved, ^context.cleared[@misfiled])
        )

      undone =
        Actor.as(context.member, fn ->
          Dedup.redecide(pair.id, :distinct, context.member)
        end)

      assert undone == {:error, {:position_taken, hd(context.added)}}

      scanned!(3_000)

      assert carrier(@misfiled) == kept
      assert Enum.map(@added, &carrier/1) == context.added
      assert {:recycled, _, _} = Lifecycle.state(context.cleared[@misfiled])
    end

    test "stays where it is once the recycle bin's window has closed", context do
      placed = Enum.map(context.added, &Catalog.wholes_of/1)

      later = DateTime.add(DateTime.utc_now(), Lifecycle.window_days() + 1, :day)
      Actor.as(Principals.system!().id, fn -> Lifecycle.purge_expired(later) end)
      scanned!(3_000)

      for {_path, recycled} <- context.cleared,
          do: assert({:purged, _, _} = Lifecycle.state(recycled))

      for added <- context.added, do: assert({:live, _} = Lifecycle.state(added))
      assert Enum.map(@added, &carrier/1) == context.added
      assert Enum.map(context.added, &Catalog.wholes_of/1) == placed
      refute "position_taken" in open_findings()
    end
  end

  test "§8.3 the episode kept is still held after either file is removed from the root", %{
    root: root,
    member: member
  } do
    kept = carrier(@right)
    decided!(member)

    File.rm!(Path.join(root.path, @right))
    scanned!(1_000)

    assert carrier(@misfiled) == kept
    assert {:live, _} = Lifecycle.state(kept)
    assert Dedup.undecided() == []
  end
end
