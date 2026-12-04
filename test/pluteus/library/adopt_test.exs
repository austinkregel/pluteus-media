defmodule Pluteus.Library.AdoptTest do
  @moduledoc """
  Adoption in place ([spec-04] §4.7, §4.8): a file the household's own tools filed
  into a library root is recorded, identified and placed where it lies, and nothing in
  the root is written, moved or removed.

  Not async: each test configures roots of its own.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError

  @t0 ~U[2026-12-04 12:00:00.000000Z]
  @settle 60

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    music = a_root!("music")
    configure([music])

    %{music: music, configured: configured}
  end

  defp a_root!(name, opts \\ [mounted: true]) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)

    if opts[:mounted] do
      sentinel = Path.join(path, Mount.sentinel())
      File.mkdir_p!(Path.dirname(sentinel))
      File.write!(sentinel, "")
    end

    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp configure(roots) do
    budget = Application.fetch_env!(:pluteus, Library) |> Keyword.fetch!(:adopt_budget_seconds)
    Application.put_env(:pluteus, Library, roots: roots, adopt_budget_seconds: budget)
  end

  # What a media manager does: write a file into the root.
  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  # Two passes a settle interval apart, so every file is seen once and then adopted.
  # Returns the second pass's report.
  defp adopt_settled! do
    Adopt.pass(now: @t0, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(@t0, @settle, :second), settle_seconds: @settle)
  end

  # Every file under a directory with its bytes, so a test can say the root holds
  # exactly what the household's tools put there.
  defp contents(directory) do
    directory
    |> Path.join("**")
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(&File.regular?/1)
    |> Map.new(&{Path.relative_to(&1, directory), File.read!(&1)})
  end

  test "a file filed into a root is adopted where it lies, placed, and left untouched",
       %{music: music} do
    tags = %{"album" => "An Album", "artist" => "An Artist", "track" => "1", "title" => "A Song"}
    relative = "An Artist/An Album/01 - A Song.flac"
    filed!(music, relative, media!(:flac, tags: tags))
    before = contents(music.path)

    report = adopt_settled!()

    assert %{"music" => %{files: [{^relative, {:adopted, :identified}}]}} = report

    assert [%Acquisition{} = adopted] =
             Repo.all(from a in Acquisition, where: a.root == "music")

    assert adopted.inbox_path == relative
    assert adopted.location == "library:music:" <> relative
    assert adopted.state == :identified
    assert adopted.mtime == File.stat!(Path.join(music.path, relative), time: :posix).mtime

    assert [{_id, :placed}] = Place.place_due(inbox!())

    [item] =
      Repo.all(
        from d in Catalog.DigitalItem, where: d.id == ^Repo.reload!(adopted).digital_item_id
      )

    assert [asset] = Catalog.assets_of(item.id)
    assert asset.location == "library:music:" <> relative

    assert contents(music.path) == before
  end

  test "a pass over a root that is not mounted walks the others, then names it",
       %{music: music} do
    films = a_root!("films", mounted: false)
    configure([music, films])

    filed!(music, "An Artist/An Album/01.flac", media!(:flac, tags: %{"album" => "An Album"}))
    filed!(films, "A Film (1999)/A Film (1999).mkv", "a film nobody may read yet")

    error = assert_raise NotMountedError, fn -> Adopt.pass(now: @t0, settle_seconds: @settle) end
    assert error.message =~ "The library root films is not mounted."

    assert Repo.exists?(from s in Pluteus.Library.Sighting, where: s.root == "music")
    refute Repo.exists?(from s in Pluteus.Library.Sighting, where: s.root == "films")
  end

  test "a file nothing decides is looked at on every pass and said once", %{music: music} do
    filed!(music, "a day out/clip.mkv", media!(:ffv1))

    adopt_settled!()
    Adopt.pass(now: DateTime.add(@t0, 2 * @settle, :second), settle_seconds: @settle)

    [acquisition] = Repo.all(from a in Acquisition, where: a.root == "music")
    assert acquisition.state == :stored

    assert [%{stage: :examine, kind: "category_undecided"}] =
             Ingest.findings_for_acquisition(acquisition.id)
  end

  test "a settled file reached after the budget is left for the next pass", %{music: music} do
    filed!(music, "An Artist/An Album/01.flac", media!(:flac, tags: %{"album" => "An Album"}))

    Adopt.pass(now: @t0, settle_seconds: @settle, budget_seconds: 0)

    assert %{"music" => %{files: [{_path, :deferred}]}} =
             Adopt.pass(
               now: DateTime.add(@t0, @settle, :second),
               settle_seconds: @settle,
               budget_seconds: 0
             )

    refute Repo.exists?(from a in Acquisition, where: a.root == "music")
  end

  test "one relative path in the inbox and in a root is two files", %{music: music} do
    inbox = inbox!()
    relative = "An Artist/An Album/01.flac"
    tags = %{"album" => "An Album", "track" => "1"}

    drop!(inbox, relative, media!(:flac, tags: tags))
    filed!(music, relative, media!(:flac, tags: tags, frequency: 660))

    acquire_settled!(inbox, @t0)
    adopt_settled!()

    assert [inbox_one, root_one] =
             Repo.all(from a in Acquisition, where: a.inbox_path == ^relative, order_by: a.root)
             |> Enum.sort_by(&(&1.root || ""))

    assert inbox_one.root == nil
    assert root_one.root == "music"
    assert Ingest.acquisitions_from(relative) == [inbox_one]
  end
end
