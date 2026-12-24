defmodule Pluteus.RebuildTest do
  @moduledoc "A rebuild clears what placement derived and places every acquisition again."

  use Pluteus.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Pluteus.MusicFixtures

  alias Pluteus.Consumption
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Rebuild
  alias Pluteus.Repo
  alias Pluteus.Storage

  setup %{actor: member} do
    library = library!()
    {:ok, _star} = Consumption.star(member.id, library.artist_id)

    loose = Repo.one!(from a in Acquisition, where: like(a.inbox_path, "%untitled.wav"))

    {:ok, _recycling} =
      Lifecycle.recycle(loose.id, Principals.system!().id, with_aggregated: true)

    %{library: library, loose: loose, member: member}
  end

  test "clearing leaves no catalogue row, resets every acquisition and deletes the derived files",
       %{loose: loose} do
    writes = Repo.aggregate("catalog_writes", :count)
    thumbnail = "presentation/t#{System.unique_integer([:positive])}/poster.png"
    :ok = Storage.put(thumbnail, "png")
    plan = Rebuild.plan()

    assert plan.recycled == 1
    assert loose.location in plan.files
    assert thumbnail in plan.files

    Rebuild.clear!()

    for table <- [:works, :expressions, :manifestations, :assets, :ingest_findings, :stars] do
      assert Repo.aggregate(to_string(table), :count) == 0, "#{table} still holds rows"
    end

    assert Repo.aggregate("catalog_writes", :count) == writes
    assert Repo.get(Acquisition, loose.id) == nil
    refute Enum.any?(plan.files, &Storage.exists?/1)

    for acquisition <- Repo.all(Acquisition) do
      assert %{state: :stored, digital_item_id: nil, category: nil, format: nil} = acquisition
      assert Storage.exists?(acquisition.location)
    end
  end

  test "placing again rebuilds the album and carries the star to the artist the same keys name",
       %{library: library, member: member} do
    plan = Rebuild.clear!()
    states = Rebuild.place_all!()

    assert Map.keys(states) == [:placed]
    assert Rebuild.restar!(plan.stars) == []

    [%{res_id: artist}] = Consumption.starred(member.id)
    refute artist == library.artist_id

    assert Repo.one!(
             from n in "nomens",
               where: n.res_id == type(^artist, Ecto.UUID),
               select: min(n.nomen_string)
           ) == library.artist

    so_what = Repo.one!(from a in Acquisition, where: like(a.inbox_path, "%01 So What.flac"))
    assert so_what.category == "music_recording"
    assert Ingest.findings_for_acquisition(so_what.id) == []
  end
end
