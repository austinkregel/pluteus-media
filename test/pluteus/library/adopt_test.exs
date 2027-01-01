defmodule Pluteus.Library.AdoptTest do
  @moduledoc "Adoption in place: a file filed into a library root is recorded, identified and placed where it lies."

  use Pluteus.DataCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Actor
  alias Pluteus.Analysis
  alias Pluteus.AnalysisTools
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Television
  alias Pluteus.Onboarding
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError
  alias Pluteus.StorageServices
  alias Pluteus.Workers.ScheduleVerification
  alias Pluteus.Workers.VerifyAsset

  @moduletag :no_actor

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

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp adopt_settled! do
    Adopt.pass(now: @t0, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(@t0, @settle, :second), settle_seconds: @settle)
  end

  defp contents(directory) do
    directory
    |> Path.join("**")
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(&File.regular?/1)
    |> Map.new(&{Path.relative_to(&1, directory), File.read!(&1)})
  end

  test "spec-04 §4.7 a file filed into a root is adopted where it lies, placed, and left untouched",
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

  test "spec-06 §6.5 a file is adopted before any Administrator exists", %{music: music} do
    refute Onboarding.onboarded?()
    filed!(music, "01.flac", media!(:flac, tags: %{"album" => "An Album"}))

    assert %{"music" => %{files: [{"01.flac", {:adopted, :identified}}]}} = adopt_settled!()

    [adopted] = Repo.all(from a in Acquisition, where: a.root == "music")
    assert [%{type: "acquired"}] = PlatformEvents.about_acquisition(adopted.id)
  end

  test "an adoption whose arrival cannot be attributed leaves no record", %{music: music} do
    without_the_system_principal!()
    filed!(music, "01.flac", media!(:flac))

    assert_raise Ecto.NoResultsError, fn -> adopt_settled!() end

    refute Repo.exists?(from a in Acquisition, where: a.root == "music")
    assert Repo.exists?(from s in Pluteus.Library.Sighting, where: s.root == "music")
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

  describe "spec-04 §4.8 a file nothing decided is examined again" do
    setup %{music: music} do
      filed!(music, "a day out/clip.mkv", media!(:ffv1))
      adopt_settled!()
      pass_at!(@settle * 2)

      [undecided] = Repo.all(from a in Acquisition, where: a.root == "music")
      assert %Acquisition{state: :stored, examined_among: "" <> _digest} = undecided
      undecided |> Ecto.Changeset.change(media_class: :audio) |> Repo.update!()

      %{undecided: undecided}
    end

    test "not while nothing around it changes", %{undecided: undecided} do
      assert %{"music" => %{files: [{_path, :undecided}], walk_again: :not_needed}} =
               pass_at!(@settle * 3)

      assert Repo.reload!(undecided).state == :stored
    end

    test "when a file arrives beside it", %{music: music, undecided: undecided} do
      filed!(music, "a day out/notes.txt", "a note")
      pass_at!(@settle * 3)

      assert Repo.reload!(undecided).state == :identified
    end

    test "when its finding is cleared", %{undecided: undecided} do
      [finding] = Ingest.findings_for_acquisition(undecided.id)
      {:ok, _cleared} = Ingest.clear_finding(finding.id, Principals.system!().id)
      pass_at!(@settle * 3)

      assert Repo.reload!(undecided).state == :identified
    end

    test "by a later pass where this one has spent its budget",
         %{music: music, undecided: undecided} do
      filed!(music, "a day out/notes.txt", "a note")

      spent =
        Adopt.pass(
          now: DateTime.add(@t0, @settle * 3, :second),
          settle_seconds: @settle,
          budget_seconds: 0
        )

      assert %{"music" => %{walk_again: :now}} = spent
      assert Repo.reload!(undecided).state == :stored

      pass_at!(@settle * 4)
      assert Repo.reload!(undecided).state == :identified
    end
  end

  test "a file nothing decides is said once", %{music: music} do
    filed!(music, "a day out/clip.mkv", media!(:ffv1))

    adopt_settled!()
    Adopt.pass(now: DateTime.add(@t0, 2 * @settle, :second), settle_seconds: @settle)

    [acquisition] = Repo.all(from a in Acquisition, where: a.root == "music")
    assert acquisition.state == :stored

    assert [%{stage: :examine, kind: "category_undecided"}] =
             Ingest.findings_for_acquisition(acquisition.id)
  end

  test "an undecided file of a format the registry does not name records the format's own name",
       %{music: music} do
    gif = Base.decode64!("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
    filed!(music, "a day out/scan 4.gif", gif)

    adopt_settled!()

    [acquisition] = Repo.all(from a in Acquisition, where: a.root == "music")

    assert [%{kind: "category_undecided", detail: detail} = finding] =
             Ingest.findings_for_acquisition(acquisition.id)

    assert detail["format_name"] == "Graphics Interchange Format"
    assert {"Format", "Graphics Interchange Format"} in PluteusWeb.FindingFacts.facts(finding)
  end

  test "a file nothing can decode says what its bytes show, and is examined for it once",
       %{music: music} do
    filed!(music, "An Album/clip.mov", :binary.copy(<<0>>, 65_536) <> undecodable(600))

    adopt_settled!()

    [acquisition] = Repo.all(from a in Acquisition, where: a.root == "music")
    assert [finding] = Ingest.findings_for_acquisition(acquisition.id)
    assert finding.kind == "undecodable"

    assert %{"size" => 66_136, "empty" => 65_536, "data_from" => 65_536} = finding.detail["bytes"]

    marked = put_in(finding.detail, ["bytes", "size"], 1)
    finding |> Ecto.Changeset.change(detail: marked) |> Repo.update!()
    pass_at!(2 * @settle)
    assert [%{detail: ^marked}] = Ingest.findings_for_acquisition(acquisition.id)

    without = Map.delete(finding.detail, "bytes")
    finding |> Repo.reload!() |> Ecto.Changeset.change(detail: without) |> Repo.update!()
    pass_at!(3 * @settle)
    assert [%{id: id, detail: regained}] = Ingest.findings_for_acquisition(acquisition.id)
    assert id == finding.id
    assert regained == finding.detail
  end

  test "a file a document beside it later decides is examined, and what was said is answered",
       %{music: music} do
    filed!(music, "a day out/clip.mkv", media!(:ffv1))
    adopt_settled!()
    [acquisition] = Repo.all(from a in Acquisition, where: a.root == "music")

    filed!(
      music,
      "a day out/clip.xml",
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<movie><title>A Day Out</title></movie>\n)
    )

    pass_at!(@settle * 2)

    assert %Acquisition{state: :identified, category: "film"} = Repo.reload!(acquisition)

    assert [%{kind: "category_undecided", cleared_at: cleared}] =
             Ingest.findings_for_acquisition(acquisition.id)

    refute is_nil(cleared)
  end

  test "§4.6 a note beside a video in a root is its description, and a program there is a finding",
       %{music: music} do
    note = String.duplicate("Thank you for downloading this release, and please seed it.\n", 200)

    filed!(music, "A Show/Season 1/A Show - S01E01.mkv", media!(:film))
    filed!(music, "A Show/Season 1/Downloaded from a site.txt", note)
    filed!(music, "A Show/about the show.txt", note)
    filed!(music, "A Show/Season 1/Remove-Dub.bat", "echo hello\r\n")
    adopt_settled!()

    adopted =
      from(a in Acquisition, where: a.root == "music")
      |> Repo.all()
      |> Map.new(&{&1.inbox_path, &1})

    for path <- ["A Show/Season 1/Downloaded from a site.txt", "A Show/about the show.txt"] do
      assert %Acquisition{media_class: :companion, companion_kind: "description"} = adopted[path]
    end

    program = adopted["A Show/Season 1/Remove-Dub.bat"]
    assert program.state == :stored
    assert [%{kind: "program"}] = Ingest.findings_for_acquisition(program.id)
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

  test "a share's recycle bin is not the library", %{music: music} do
    filed!(music, "#recycle/An Artist/01.flac", media!(:flac, tags: %{"album" => "An Album"}))

    assert %{"music" => %{files: [], held_back: held_back}} = adopt_settled!()
    assert {"#recycle", :ignored} in held_back
  end

  describe "§4.9: what the tools maintaining a root change" do
    test "a file renamed keeps its record and its asset, and only its location changes",
         %{music: music} do
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)

      File.rename!(
        Path.join(music.path, "An Artist/An Album/01.flac"),
        Path.join(music.path, "An Artist/An Album/01 - A Song.flac")
      )

      renamed_at = @settle * 2
      assert %{"music" => %{files: [{_, :unsettled}], gone: []}} = pass_at!(renamed_at)

      assert %{"music" => %{files: [{"An Artist/An Album/01 - A Song.flac", moved}], gone: []}} =
               pass_at!(renamed_at + @settle)

      assert moved == {:moved, "library:music:An Artist/An Album/01.flac"}

      assert [%Acquisition{id: id} = now] =
               Repo.all(from a in Acquisition, where: a.root == "music")

      assert id == adopted.id
      assert now.location == "library:music:An Artist/An Album/01 - A Song.flac"
      assert Repo.get!(Asset, id).location == now.location
      assert Ingest.findings_for_acquisition(id) == []
    end

    test "a file gone is recorded once as removed, not checked as damaged, and its holding stays",
         %{music: music} do
      {adopted, item} = placed_track!(music, "An Artist/An Album/01.flac", 1)
      File.rm!(Path.join(music.path, "An Artist/An Album/01.flac"))

      assert %{"music" => %{gone: [{"An Artist/An Album/01.flac", :removed}]}} =
               pass_at!(@settle * 2)

      assert %{"music" => %{gone: [{_, :still_missing}]}} = pass_at!(@settle * 3)

      assert %Acquisition{missing_since: missing} = Repo.reload!(adopted)
      refute is_nil(missing)

      assert [%{kind: "library_file_removed", cleared_at: nil}] =
               Ingest.findings_for_acquisition(adopted.id)

      refute adopted.id in Enum.map(Assets.unverified(), & &1.id)
      assert {:live, _} = Lifecycle.state(item)
    end

    test "a file gone and found again at its path resolves the removal", %{music: music} do
      bytes = media!(:flac, tags: track_tags(1))
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", bytes)
      path = Path.join(music.path, "An Artist/An Album/01.flac")

      File.rm!(path)
      pass_at!(@settle * 2)

      File.write!(path, bytes)
      File.touch!(path, adopted.mtime)

      assert %{"music" => %{files: [{_, :returned}]}} = pass_at!(@settle * 3)
      assert %Acquisition{missing_since: nil} = Repo.reload!(adopted)

      assert [%{kind: "library_file_removed", cleared_at: cleared}] =
               Ingest.findings_for_acquisition(adopted.id)

      refute is_nil(cleared)
    end

    test "a file gone before it was placed leaves nothing, and what was said about it is resolved",
         %{music: music} do
      filed!(music, "a day out/clip.mkv", media!(:ffv1))
      adopt_settled!()
      [stored] = Repo.all(from a in Acquisition, where: a.root == "music")

      assert [%{kind: "category_undecided", cleared_at: nil}] =
               Ingest.findings_for_acquisition(stored.id)

      File.rm!(Path.join(music.path, "a day out/clip.mkv"))

      assert %{"music" => %{gone: [{"a day out/clip.mkv", :released}]}} = pass_at!(@settle * 2)
      refute is_nil(Repo.reload!(stored).inbox_released_at)
      assert [%{cleared_at: cleared}] = Ingest.findings_for_acquisition(stored.id)
      refute is_nil(cleared)
    end

    test "nothing is taken for gone while a file the size of a missing one is still settling",
         %{music: music} do
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)

      File.rename!(
        Path.join(music.path, "An Artist/An Album/01.flac"),
        Path.join(music.path, "Elsewhere/01.flac") |> tap(&File.mkdir_p!(Path.dirname(&1)))
      )

      assert %{"music" => %{gone: []}} = pass_at!(@settle * 2)
      assert %Acquisition{missing_since: nil} = Repo.reload!(adopted)
      assert Ingest.findings_for_acquisition(adopted.id) == []
    end

    test "nothing is taken for gone by a pass whose budget ran out before a possible move",
         %{music: music} do
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)

      File.rename!(
        Path.join(music.path, "An Artist/An Album/01.flac"),
        Path.join(music.path, "An Artist/An Album/01 - A Song.flac")
      )

      pass_at!(@settle * 2)

      assert %{"music" => %{files: [{_, :deferred}], gone: []}} =
               Adopt.pass(
                 now: DateTime.add(@t0, @settle * 3, :second),
                 settle_seconds: @settle,
                 budget_seconds: 0
               )

      assert %Acquisition{missing_since: nil} = Repo.reload!(adopted)
    end

    test "a better copy filed under a new name takes the place of the track that left",
         %{music: music} do
      {old, item} = placed_track!(music, "An Artist/An Album/01 - A Song.mp3", 1, :mp3)
      Normalize.normalize_due(fn _class -> nil end)

      {:ok, %{tools: v1}} = Analysis.describe(AnalysisTools.Second)

      :ok = StorageServices.want_only([old.id])
      service = an_approved_service!(["music"])
      {:ok, [work]} = StorageServices.claim(service, service.roots)
      :recorded = send_sound(service, work, sound_of(work))

      for input <- Analysis.due("second-tool", "1"),
          do: {:ok, _} = Analysis.analyse(AnalysisTools.Second, input, v1)

      assert Analysis.due("second-tool", "1") == []
      :ok = StorageServices.want_only([])

      File.rm!(Path.join(music.path, "An Artist/An Album/01 - A Song.mp3"))
      filed!(music, "An Artist/An Album/01 - A Song.flac", media!(:flac, tags: track_tags(1)))

      pass_at!(@settle * 2)
      assert %{"music" => %{files: [{_, {:adopted, :identified}}]}} = pass_at!(@settle * 3)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      new = Repo.get!(Acquisition, new_id)

      assert new.digital_item_id == item
      assert Repo.reload!(old).state == :superseded
      assert {:recycled, _, _} = Lifecycle.state(old.id)
      assert {:live, _} = Lifecycle.state(new.id)

      assert [%{kind: "library_file_removed", cleared_at: cleared}] =
               Ingest.findings_for_acquisition(old.id)

      refute is_nil(cleared)

      Normalize.normalize_due(fn _class -> nil end)
      assert [input] = Analysis.due("second-tool", "1")
      assert input.source_id == item
    end

    test "a file replaced or removed before it was placed is not placed, and the one in its place is",
         %{music: music} do
      replaced = "An Artist/An Album/01.flac"
      removed = "An Artist/An Album/02.flac"
      path = filed!(music, replaced, media!(:flac, tags: track_tags(1)))
      filed!(music, removed, media!(:flac, tags: track_tags(2), frequency: 660))
      adopt_settled!()

      [old, gone] = Repo.all(from a in Acquisition, order_by: a.inbox_path)
      assert old.state == :identified

      filed!(music, replaced, media!(:flac, tags: track_tags(1), frequency: 880))
      File.touch!(path, old.mtime + 100)
      File.rm!(Path.join(music.path, removed))
      pass_at!(@settle * 2)
      pass_at!(@settle * 3)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      assert Repo.get!(Acquisition, new_id).inbox_path == replaced
      refute new_id == old.id
      assert [nil, nil] = for(a <- [old, gone], do: Repo.reload!(a).digital_item_id)
    end

    test "a track at the position of one that still has its file is a finding", %{music: music} do
      {_old, item} = placed_track!(music, "An Artist/An Album/01.flac", 1)

      filed!(
        music,
        "An Artist/An Album/01 again.flac",
        media!(:flac, tags: track_tags(1), frequency: 660)
      )

      pass_at!(@settle * 2)
      pass_at!(@settle * 3)

      assert [{new_id, :finding}] = Place.place_due(inbox!())
      assert [%{kind: "position_taken"}] = Ingest.findings_for_acquisition(new_id)
      assert Repo.get!(Acquisition, new_id).digital_item_id == nil
      assert {:live, _} = Lifecycle.state(item)
    end

    test "a film replaced in its own directory is the same holding, its streams readdressed",
         %{music: music} do
      relative = "Movies/A Film (1999)/A Film (1999).mkv"
      filed!(music, relative, media!(:film, audio: [{"eng", "aac", nil}, {"fra", "aac", nil}]))
      adopt_settled!()
      assert [{old_id, :placed}] = Place.place_due(inbox!())
      old = Repo.get!(Acquisition, old_id)
      manifestation = Repo.get!(Catalog.DigitalItem, old.digital_item_id).manifestation_id
      before = tracks(manifestation)

      path =
        filed!(music, relative, media!(:film, audio: [{"eng", "aac", nil}, {"deu", "aac", nil}]))

      File.touch!(path, old.mtime + 100)

      pass_at!(@settle * 2)

      assert %{"music" => %{files: [{^relative, {:replaced, {:adopted, :identified}}}]}} =
               pass_at!(@settle * 3)

      assert {:recycled, _, _} = Lifecycle.state(old.id)

      assert [%{kind: "library_file_removed", cleared_at: nil}] =
               Ingest.findings_for_acquisition(old.id)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      assert Repo.get!(Acquisition, new_id).digital_item_id == old.digital_item_id
      assert Repo.reload!(old).state == :superseded

      after_ = tracks(manifestation)
      assert after_["eng"] == before["eng"]
      assert after_["deu"] not in [nil | Map.values(before)]
      refute Map.has_key?(after_, "fra")
      assert {:recycled, _, _} = Lifecycle.state(before["fra"])
    end

    test "a companion rewritten at its path beside another is the same companion",
         %{music: music} do
      filed!(music, "An Artist/An Album/cover.jpg", media!(:jpeg))
      filed!(music, "An Artist/An Album/folder.jpg", media!(:jpeg, size: "32x24"))
      adopt_settled!()
      assert [{_, :placed}, {_, :placed}] = Place.place_due(inbox!())

      [old] =
        Repo.all(from a in Acquisition, where: a.inbox_path == "An Artist/An Album/cover.jpg")

      assert old.media_class == :companion

      path = filed!(music, "An Artist/An Album/cover.jpg", media!(:jpeg, size: "80x60"))
      File.touch!(path, old.mtime + 100)
      pass_at!(@settle * 2)
      pass_at!(@settle * 3)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      assert Repo.get!(Acquisition, new_id).digital_item_id == old.digital_item_id
      assert Repo.reload!(old).state == :superseded
    end

    test "a film filed beside another where one left is a holding of its own", %{music: music} do
      filed!(music, "Movies/Two/One.mkv", media!(:film, audio: [{"eng", "aac", nil}]))
      filed!(music, "Movies/Two/Two.mkv", media!(:film, audio: [{"fra", "aac", nil}]))
      adopt_settled!()
      assert [{_, :placed}, {_, :placed}] = Place.place_due(inbox!())

      [one] = Repo.all(from a in Acquisition, where: a.inbox_path == "Movies/Two/One.mkv")
      File.rm!(Path.join(music.path, "Movies/Two/One.mkv"))
      filed!(music, "Movies/Two/Three.mkv", media!(:film, audio: [{"deu", "aac", nil}]))

      pass_at!(@settle * 2)
      pass_at!(@settle * 3)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      refute Repo.get!(Acquisition, new_id).digital_item_id == one.digital_item_id
      assert Repo.reload!(one).state == :placed

      assert [%{kind: "library_file_removed", cleared_at: nil}] =
               Ingest.findings_for_acquisition(one.id)
    end
  end

  describe "what is read beside a file in a root ([spec-04] §4.6, §6.3)" do
    test "a document taken from the inbox says nothing of a root's file in a directory of its name",
         %{music: music} do
      inbox = inbox!()
      film = "A Film (1999)/A Film (1999).mkv"

      document =
        ~s(<?xml version="1.0" encoding="UTF-8"?>\n<movie><title>A Film</title></movie>\n)

      drop!(inbox, film, media!(:ffv1))
      drop!(inbox, "A Film (1999)/A Film (1999).xml", document)
      acquire_settled!(inbox, @t0)
      place_all!(inbox)

      assert Repo.exists?(
               from a in Acquisition,
                 where: is_nil(a.root) and a.inbox_path == "A Film (1999)/A Film (1999).xml",
                 where: a.companion_kind == "metadata" and not is_nil(a.inbox_released_at)
             )

      filed!(music, film, media!(:ffv1, frequency: 660))
      adopt_settled!()

      assert [%Acquisition{state: :stored} = adopted] =
               Repo.all(from a in Acquisition, where: a.root == "music")

      assert [%{kind: "category_undecided"}] = Ingest.findings_for_acquisition(adopted.id)
    end

    test "an episode filed under a kind folder is numbered and keyed by its root's match file",
         %{music: music} do
      shows = a_root!("shows")
      configure([music, shows])

      episode = "Live Action/King of the Hill/Season 12/1208 - The Minh Who Knew Too Much.mkv"

      match_file = """
      Title: King of the Hill
      Year: 1997
      ImdbId: tt0118375
      Episode: S12E08: Season 12/1208 - The Minh Who Knew Too Much.mkv
      """

      filed!(shows, episode, media!(:film))
      filed!(shows, "Live Action/King of the Hill/.plexmatch", match_file)
      adopt_settled!()
      Place.place_due(inbox!())

      [adopted] =
        Repo.all(from a in Acquisition, where: a.root == "shows" and a.inbox_path == ^episode)

      assert adopted.state == :placed
      assert %{"season" => "12", "episode" => "8"} = adopted.container_tags

      assert {adopted.id, :keyed} in Television.key_due()

      assert %{"series" => "tt0118375", "season" => 12, "episode" => 8} =
               Repo.one!(
                 from m in MatchRecord,
                   where: m.asset_id == ^adopted.id and m.res_id == ^work_of(adopted),
                   select: m.query
               )
    end

    test "an episode in a root that is not mounted is not keyed, and the pass names the root",
         %{music: music} do
      shows = a_root!("shows")
      configure([music, shows])

      episode = "Live Action/King of the Hill/Season 12/1208.mkv"
      filed!(shows, episode, media!(:film))

      filed!(
        shows,
        "Live Action/King of the Hill/.plexmatch",
        "Title: King of the Hill\nImdbId: tt0118375\nEpisode: S12E08: Season 12/1208.mkv\n"
      )

      adopt_settled!()
      Place.place_due(inbox!())
      File.rm!(Path.join(shows.path, Mount.sentinel()))

      error = assert_raise NotMountedError, fn -> Television.key_due() end
      assert error.message =~ "The library root shows is not mounted."
      refute Repo.exists?(from m in MatchRecord, where: m.source == "imdb")
    end
  end

  describe "verifying a file where it lies ([spec-03] §5.4)" do
    test "a file placed from a root was checked once when adoption read it, and one from the inbox was not",
         %{music: music} do
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)
      read_at = adopted.inserted_at

      assert [%{outcome: :verified, occurred_at: ^read_at}] = Assets.verifications_of(adopted.id)
      assert %Asset{verified_at: ^read_at} = Repo.get!(Asset, adopted.id)
      refute adopted.id in Enum.map(Assets.unverified(), & &1.id)

      inbox = inbox!()
      drop!(inbox, "An Artist/Another Album/01.flac", media!(:flac, tags: track_tags(2)))
      [from_inbox] = acquired(acquire_settled!(inbox))
      place_all!(inbox)

      assert Assets.verifications_of(from_inbox) == []
      assert %Asset{verified_at: nil} = Repo.get!(Asset, from_inbox)
      assert from_inbox in Enum.map(Assets.unverified(), & &1.id)
    end

    test "bytes changed under the same size and time are a mismatch, and the file stays",
         %{music: music} do
      relative = "An Artist/An Album/01.flac"
      {adopted, _item} = placed_track!(music, relative, 1)
      path = Path.join(music.path, relative)
      service = an_approved_service!(["music"])

      assert :ok = perform_job(VerifyAsset, %{asset_id: adopted.id})
      assert read_all!(service) == [adopted.id]

      bytes = File.read!(path)
      kept = binary_part(bytes, 0, byte_size(bytes) - 1)
      File.write!(path, kept <> <<Bitwise.bxor(:binary.last(bytes), 0xFF)>>)
      File.touch!(path, adopted.mtime)
      rewritten = File.read!(path)

      assert :ok = perform_job(VerifyAsset, %{asset_id: adopted.id})
      assert read_all!(service) == [adopted.id]

      assert [:verified, :verified, :mismatched] =
               Enum.map(Assets.verifications_of(adopted.id), & &1.outcome)

      pass_at!(@settle * 2)

      assert %Acquisition{state: :placed, missing_since: nil} = Repo.reload!(adopted)
      assert Repo.get!(Asset, adopted.id).location == adopted.location
      assert File.read!(path) == rewritten
    end

    test "a file whose size or time changed is left to the next pass, and nothing is recorded",
         %{music: music} do
      relative = "An Artist/An Album/01.flac"
      {adopted, _item} = placed_track!(music, relative, 1)
      path = Path.join(music.path, relative)
      bytes = File.read!(path)
      adoption_read = Assets.verifications_of(adopted.id)

      File.write!(path, bytes <> "a longer file")
      File.touch!(path, adopted.mtime)

      assert {:cancel, :replaced_in_its_library_root} =
               perform_job(VerifyAsset, %{asset_id: adopted.id})

      File.write!(path, bytes)
      File.touch!(path, adopted.mtime + 60)

      assert {:not_checked, :replaced} = Assets.verify(adopted.id)
      assert Assets.verifications_of(adopted.id) == adoption_read
    end

    test "a file gone before a pass noticed is not reported unreadable", %{music: music} do
      relative = "An Artist/An Album/01.flac"
      {adopted, _item} = placed_track!(music, relative, 1)
      adoption_read = Assets.verifications_of(adopted.id)
      File.rm!(Path.join(music.path, relative))

      assert {:cancel, :gone_from_its_library_root} =
               perform_job(VerifyAsset, %{asset_id: adopted.id})

      assert Assets.verifications_of(adopted.id) == adoption_read
    end

    test "a check in a root that is not mounted fails naming it, and records nothing",
         %{music: music} do
      {adopted, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)
      adoption_read = Assets.verifications_of(adopted.id)
      File.rm!(Path.join(music.path, Mount.sentinel()))

      error =
        assert_raise NotMountedError, fn -> perform_job(VerifyAsset, %{asset_id: adopted.id}) end

      assert error.message =~ "The library root music is not mounted."
      assert Assets.verifications_of(adopted.id) == adoption_read
    end

    test "the schedule queues every other file, then names the root that is not mounted",
         %{music: music} do
      films = a_root!("films")
      configure([music, films])
      checks = Application.fetch_env!(:pluteus, Assets)
      on_exit(fn -> Application.put_env(:pluteus, Assets, checks) end)
      Application.put_env(:pluteus, Assets, library_corruption_checks: true)

      {in_music, _item} = placed_track!(music, "An Artist/An Album/01.flac", 1)
      {in_films, _item} = placed_track!(films, "An Artist/Another Album/01.flac", 2)
      File.rm!(Path.join(films.path, Mount.sentinel()))

      long_ago = DateTime.add(DateTime.utc_now(), -(music.verification_interval_seconds + 1))

      Actor.as(Principals.system!().id, fn ->
        Repo.update_all(from(a in Asset, where: a.id in ^[in_music.id, in_films.id]),
          set: [verified_at: long_ago]
        )
      end)

      error = assert_raise NotMountedError, fn -> perform_job(ScheduleVerification, %{}) end
      assert error.message =~ "The library root films is not mounted."

      queued = Enum.map(all_enqueued(worker: VerifyAsset), & &1.args["asset_id"])
      assert in_music.id in queued
      refute in_films.id in queued
    end
  end

  defp work_of(acquisition) do
    Repo.one!(
      from x in Catalog.Expression,
        join: e in Catalog.Embodiment,
        on: e.expression_id == x.id,
        join: d in Catalog.DigitalItem,
        on: d.manifestation_id == e.manifestation_id,
        where: d.id == ^acquisition.digital_item_id and not e.augmentation,
        select: x.work_id
    )
  end

  defp pass_at!(seconds),
    do: Adopt.pass(now: DateTime.add(@t0, seconds, :second), settle_seconds: @settle)

  defp track_tags(track),
    do: %{"album" => "An Album", "album_artist" => "An Artist", "track" => "#{track}"}

  defp placed_track!(root, relative, track_or_bytes, recipe \\ :flac)

  defp placed_track!(root, relative, track, recipe) when is_integer(track),
    do: placed_track!(root, relative, media!(recipe, tags: track_tags(track)), recipe)

  defp placed_track!(root, relative, bytes, _recipe) do
    filed!(root, relative, bytes)
    adopt_settled!()
    assert [{id, :placed}] = Place.place_due(inbox!())
    acquisition = Repo.get!(Acquisition, id)
    {acquisition, acquisition.digital_item_id}
  end

  defp tracks(manifestation_id) do
    addresses = Enum.filter(Catalog.addresses_of(manifestation_id), &(&1.selector_type == :track))
    live = Lifecycle.live_among(Enum.map(addresses, & &1.id))

    for a <- addresses, MapSet.member?(live, a.id), into: %{} do
      {a.stream_language || to_string(a.stream_kind), a.id}
    end
  end
end
