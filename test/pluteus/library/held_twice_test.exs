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

    filed!(root, "Copper Tides/.plexmatch", """
    Title: Copper Tides
    Episode: S01E01: Season 1/101.mkv
    Episode: S03E05: Season 3/305.mkv
    """)

    {:ok, member} = Principals.create_principal(%{role: "member"})
    scanned!(0)
    %{root: root, member: member.id}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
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
