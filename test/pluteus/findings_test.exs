defmodule Pluteus.FindingsTest do
  @moduledoc "Findings gathered by cause, paged, searched, set aside, reopened and tried again."

  use Pluteus.DataCase, async: true

  import Pluteus.FindingFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Operations
  alias Pluteus.Principals

  @anyone %Profile{}

  setup do
    _system = Principals.system!()
    :ok
  end

  describe "a group" do
    test "is a format in one library, whichever version of the format each file is" do
      for {root, path, format} <- [
            {"books", "a/one.rar", "fmt/411"},
            {"books", "b/two.rar", "fmt/613"},
            {"books", "b/three.rar", "fmt/411"},
            {"music", "c/four.rar", "fmt/411"}
          ],
          do: found!("undecodable", lying!(root, path), %{"format" => format})

      assert [
               %{name: "RAR", cause: :format, libraries: ["books"], count: 3, folders: 2},
               %{name: "RAR", cause: :format, libraries: ["music"], count: 1, folders: 1}
             ] = Findings.groups("undecodable", @anyone)
    end

    test "is the format the bytes matched where the registry names none" do
      found!("undecodable", lying!("books", "a/one.mobi"), %{
        "format" => "fmt/396",
        "bytes" => %{"format" => "Mobipocket"}
      })

      assert [%{name: "Mobipocket", cause: :format}] = Findings.groups("undecodable", @anyone)
    end

    test "is the file's extension where no format was recorded" do
      found!("format_unidentifiable", lying!("books", "a/one.Epub"), %{"error" => "refused"})
      found!("program", lying!("anime", "b/setup.bat"), %{"format_name" => "Batch file"})

      assert [%{name: "EPUB", cause: :extension}] =
               Findings.groups("format_unidentifiable", @anyone)

      assert [%{name: "BAT", cause: :extension}] = Findings.groups("program", @anyone)
    end

    test "is the series an episode belongs to, across its seasons, by the name it resolves to" do
      episodes =
        for {season, episode} <- [{1, 1}, {1, 2}, {2, 1}] do
          "shows"
          |> placed!("Pinwheel/Season #{season}/e#{episode}.mkv", "television_episode")
          |> tap(
            &found!(
              "episode_not_in_source",
              &1,
              %{"series" => "tt0000001", "season" => season, "episode" => episode},
              :match
            )
          )
        end

      series!("Pinwheel", episodes)

      assert [%{name: "Pinwheel", cause: :series, count: 3, seasons: 2, folders: 2}] =
               Findings.groups("episode_not_in_source", @anyone)
    end

    test "is the series an unplaced episode sits in, with no identifier recorded" do
      episode = placed!("shows", "Square Peg/s01e01.mkv", "television_episode")
      series!("Square Peg", [episode])
      found!("numbered_only_by_file_name", episode, %{"season" => 1, "episode" => 1}, :place)

      assert [%{name: "Square Peg", cause: :series}] =
               Findings.groups("numbered_only_by_file_name", @anyone)
    end

    test "is the series' identifier where the catalogue names no series" do
      episode = placed!("shows", "Round Hole/s01e01.mkv", "television_episode")
      found!("episode_not_in_source", episode, %{"series" => "tt0000002"}, :match)

      assert [%{name: "tt0000002"}] = Findings.groups("episode_not_in_source", @anyone)
    end

    test "is an identifier's scheme, in every library it was read in" do
      for {root, path} <- [{"music", "a/one.flac"}, {"singles", "b/two.flac"}],
          do: found!("identifier_malformed", lying!(root, path), %{"scheme" => "isrc"}, :match)

      assert [%{name: "ISRC", cause: :scheme, libraries: ["music", "singles"], count: 2}] =
               Findings.groups("identifier_malformed", @anyone)
    end

    test "is the outermost folder, or the outermost two for a recording" do
      for disc <- 1..2 do
        file = lying!("music", "The Examples/First Album/CD#{disc}/01.flac")
        found!("position_taken", file, %{}, :place)
        found!("recording_cut_short", file, %{}, :play)
      end

      assert [%{name: "The Examples", cause: :folder, count: 2, folders: 2}] =
               Findings.groups("position_taken", @anyone)

      assert [%{name: "The Examples, First Album", count: 2}] =
               Findings.groups("recording_cut_short", @anyone)
    end

    test "is the library or the inbox itself for a file in no folder" do
      found!("position_taken", lying!("music", "loose.flac"), %{}, :place)
      found!("position_taken", arrived!("loose.flac"), %{}, :place)

      assert [{:inbox, "Inbox", true}, {:library, "music", false}] =
               "position_taken"
               |> Findings.groups(@anyone)
               |> Enum.map(&{&1.cause, &1.name, &1.inbox})
               |> Enum.sort()
    end

    test "is what an equation joined, whichever scheme said so" do
      item = placed!("music", "a/one.flac", "music_recording").digital_item_id

      for scheme <- ["isrc", "musicbrainz_recording", "openlibrary_work"],
          do: equated!(item, %{"identifier" => %{"scheme" => scheme, "value" => "1"}})

      assert [%{name: "Recordings", count: 2}, %{name: "Books", count: 1}] =
               Findings.groups("equated", @anyone)
    end

    test "is the step that failed, and a corpus by its name" do
      for {stage, subject} <- [
            corpus: %{corpus: "imdb"},
            credit: %{musicbrainz_id: Ecto.UUID.generate()}
          ],
          do: about!("transient_failure_exhausted", stage, subject)

      about!("size_disagrees", :corpus, %{corpus: "geonames"})

      assert ["Crediting", "Downloading reference databases"] =
               "transient_failure_exhausted"
               |> Findings.groups(@anyone)
               |> Enum.map(& &1.name)
               |> Enum.sort()

      assert [%{name: "GeoNames", cause: :corpus}] = Findings.groups("size_disagrees", @anyone)
    end

    test "is the library of the holding a finding is about, whatever names the holding" do
      placed = placed!("books", "a/one.epub", "ebook")
      item = Repo.get!(Pluteus.Catalog.DigitalItem, placed.digital_item_id)

      for subject <- [
            %{digital_item_id: item.id},
            %{input_id: item.id},
            %{input_id: item.manifestation_id}
          ],
          do: about!("text_not_found", :normalize, subject)

      assert [%{name: "books", cause: :library, count: 3}] =
               Findings.groups("text_not_found", @anyone)
    end

    test "is the library named by a finding about a file nothing recorded" do
      about!("library_file_unreadable", :acquire, %{location: "library:music:An Artist/01.flac"})

      assert [%{name: "An Artist", libraries: ["music"]}] =
               Findings.groups("library_file_unreadable", @anyone)
    end

    test "says its cause is not recorded, in its library, where none can be read" do
      found!("identifier_malformed", lying!("music", "a/one.flac"), %{}, :match)
      found!("identifier_malformed", lying!("books", "a/one.epub"), %{}, :match)

      assert [
               %{name: "Cause not recorded", cause: :unread, count: 1},
               %{name: "Cause not recorded", cause: :unread, count: 1}
             ] = Findings.groups("identifier_malformed", @anyone)
    end

    test "has a key that fits in an address and is its own within its kind" do
      for name <- ["Ünïcode & Söns?", "a#b", "An Artist"],
          do: found!("position_taken", lying!("music", "#{name}/01.flac"), %{}, :place)

      keys = "position_taken" |> Findings.groups(@anyone) |> Enum.map(& &1.key)

      assert [_one, _another, _third] = Enum.uniq(keys)
      assert Enum.all?(keys, &(URI.encode(&1, fn c -> URI.char_unreserved?(c) end) == &1))
    end
  end

  describe "a picture of no decided kind" do
    test "is named after a book placed beside it, of any picture format" do
      placed!("books", "An Author/A Tale/A Tale.epub", "ebook")
      placed!("books", "An Author/A Paper/A Paper.pdf", "document")
      beside = picture!("books", "An Author/A Tale/A Tale.jpg")
      paper = picture!("books", "An Author/A Paper/A Paper.webp")

      assert [%{cause: :picture_of_a_book, count: 2, key: key} = group] =
               Findings.groups("category_undecided", @anyone)

      assert group.name == "Pictures named after a book beside them"
      assert Enum.sort(Findings.ids({:group, "category_undecided", key})) == ids([beside, paper])
    end

    test "is named after a book whose name has points in it or is composed otherwise" do
      placed!("books", "An Author/A Tale, vol. 1.epub", "ebook")
      placed!("books", "An Author/Caf\u00E9.epub", "ebook")
      picture!("books", "An Author/A Tale, vol. 1.jpg")
      picture!("books", "An Author/Cafe\u0301.jpg")
      picture!("books", "An Author/A Tale, vol. 2.jpg")

      assert [{:picture_of_a_book, 2}, {:picture_of_no_book, 1}] =
               "category_undecided" |> Findings.groups(@anyone) |> Enum.map(&{&1.cause, &1.count})
    end

    test "is of no book where the name, folder, library or state differs" do
      placed!("books", "one/A Tale.epub", "ebook")
      placed!("music", "two/A Tale.pdf", "ebook")
      placed!("books", "three/A Tale.epub", "ebook")
      lying!("books", "four/A Tale.mobi")

      for path <- ["one/Another.jpg", "two/A Tale.jpg", "three/in/A Tale.jpg", "four/A Tale.jpg"],
          do: picture!("books", path)

      assert [%{cause: :picture_of_no_book, count: 4, name: "Pictures, no book of that name"}] =
               Findings.groups("category_undecided", @anyone)
    end

    test "is a picture of its format outside a library of books" do
      picture!("music", "An Artist/back.jpg")

      assert [%{cause: :format, name: "JPEG", libraries: ["music"]}] =
               Findings.groups("category_undecided", @anyone)
    end

    test "changes group when its book is placed, and both keys go on answering" do
      tale = lying!("books", "An Author/A Tale/A Tale.epub")
      moving = picture!("books", "An Author/A Tale/A Tale.jpg")
      staying = picture!("books", "An Author/Notes/Plan.jpg")

      assert [%{key: without, count: 2}] = Findings.groups("category_undecided", @anyone)

      place!(tale, "ebook")

      assert [%{cause: :picture_of_a_book, key: with_book}] =
               "category_undecided"
               |> Findings.groups(@anyone)
               |> Enum.reject(&(&1.key == without))

      assert Findings.ids({:group, "category_undecided", without}) == [staying.id]
      assert Findings.ids({:group, "category_undecided", with_book}) == [moving.id]

      Findings.set_aside({:findings, [staying.id]}, member())

      assert Findings.group("category_undecided", without, @anyone) == nil
      assert %{rows: [], next: nil} = Findings.page("category_undecided", without)
    end
  end

  describe "spec-10 §16.1 every finding" do
    test "of every kind, with nothing recorded of its cause, is in one group of its kind" do
      file = lying!("library", "a folder/a file.bin")
      for kind <- FindingWords.kinds(), do: found!(kind, file)

      overview = Findings.overview(@anyone)

      assert overview.count == length(FindingWords.kinds())
      assert Ingest.open_finding_count() == overview.count

      listed = for section <- overview.sections, kind <- section.kinds, do: kind.kind
      assert Enum.sort(listed) == FindingWords.kinds()
    end

    test "is counted once in its group, its kind, its section and the total" do
      a_mixture!()
      overview = Findings.overview(@anyone)

      for section <- overview.sections do
        assert section.count == Enum.sum_by(section.kinds, & &1.count)

        for kind <- section.kinds do
          groups = Findings.groups(kind.kind, @anyone)

          assert kind.count == Enum.sum_by(groups, & &1.count)
          assert kind.groups == length(groups)
          assert kind.largest == hd(groups)

          members = Enum.flat_map(groups, &Findings.ids({:group, kind.kind, &1.key}))
          assert Enum.sort(members) == Findings.ids({:kind, kind.kind})
        end
      end

      assert overview.count == Enum.sum_by(overview.sections, & &1.count)
      assert overview.count == Ingest.open_finding_count()
    end
  end

  test "the overview names the largest groups across all kinds, most first" do
    a_mixture!()

    assert %{largest: [%{count: 3, kind: "position_taken"}, %{count: 2}]} =
             Findings.overview(@anyone, largest: 2)
  end

  test "a kind the registry does not say is refused" do
    assert_raise ArgumentError, ~r/does not say/, fn -> Findings.groups("nothing", @anyone) end
    assert_raise ArgumentError, ~r/does not say/, fn -> Findings.ids({:kind, "nothing"}) end
  end

  describe "a page" do
    test "follows the files' places, and its cursor reaches every finding once" do
      for number <- Enum.shuffle(1..7),
          do: found!("position_taken", lying!("music", "An Artist/0#{number}.flac"), %{}, :place)

      file = lying!("music", "An Artist/03.flac" <> "x")
      for _ <- 1..3, do: found!("position_taken", file, %{}, :place)

      [%{key: key}] = Findings.groups("position_taken", @anyone)
      pages = pages(&Findings.page("position_taken", key, limit: 4, after: &1))

      assert Enum.map(pages, &length/1) == [4, 4, 2]
      rows = List.flatten(pages)
      assert rows |> Enum.map(& &1.finding.id) |> Enum.uniq() |> length() == 10
      assert Enum.map(rows, & &1.file) == Enum.sort(Enum.map(rows, & &1.file))
      assert %{library: "music", folder: "An Artist", file: "01.flac"} = hd(rows)
    end

    test "of a group with no file says none" do
      about!("size_disagrees", :corpus, %{corpus: "imdb"})
      [%{key: key}] = Findings.groups("size_disagrees", @anyone)

      assert %{rows: [%{library: nil, folder: nil, file: nil}], next: nil} =
               Findings.page("size_disagrees", key)
    end
  end

  describe "a search" do
    setup do
      titled = placed!("books", "0001/scan.epub", "ebook")
      {:ok, _} = Pluteus.Catalog.create_nomen(%{res_id: work(titled), nomen_string: "Moth Hour"})

      %{
        titled: found!("package_unreadable", titled, %{}, :match),
        filed: found!("undecodable", lying!("books", "An Author/The moth.lit")),
        foldered: found!("undecodable", lying!("books", "Moths/plate.bin")),
        other: found!("undecodable", lying!("books", "An Author/100%.bin"))
      }
    end

    test "reaches a title, a file and a folder, whatever their case", context do
      assert %{rows: rows, next: nil, count: 3} = Findings.search("moth", @anyone)

      assert rows |> Enum.map(& &1.finding) |> ids() ==
               ids([context.titled, context.filed, context.foldered])
    end

    test "takes a term as it is written", context do
      assert %{rows: [%{finding: %{id: id}}], count: 1} = Findings.search("0%", @anyone)
      assert id == context.other.id
      assert %{rows: [], count: 0} = Findings.search("nobody wrote this", @anyone)
    end

    test "is paged, and counts past the page", context do
      pages = pages(&Findings.search("moth", @anyone, limit: 2, after: &1))

      assert Enum.map(pages, &length/1) == [2, 1]

      assert pages |> List.flatten() |> Enum.map(& &1.finding) |> ids() ==
               ids([context.titled, context.filed, context.foldered])

      assert %{count: 3} = Findings.search("moth", @anyone, limit: 1)
    end

    test "is of one state", context do
      Findings.set_aside({:findings, [context.filed.id]}, member())

      assert %{count: 2} = Findings.search("moth", @anyone)

      assert %{count: 1, rows: [%{file: "The moth.lit"}]} =
               Findings.search("moth", @anyone, state: :set_aside)
    end
  end

  describe "spec-10 §16.4 setting aside" do
    setup do
      a_mixture!()
      %{principal: member(), now: ~U[2027-01-01 09:00:00.000000Z]}
    end

    test "a group leaves the open count and is listed with who and when",
         %{principal: principal, now: now} do
      [%{key: key, count: count, name: name} | _] = Findings.groups("position_taken", @anyone)
      open = Findings.counts().open

      assert Findings.set_aside({:group, "position_taken", key}, principal, now: now) == count

      assert Findings.counts() == %{open: open - count, set_aside: count, cleared: 0}
      assert Findings.group("position_taken", key, @anyone) == nil

      assert [
               %{
                 key: ^key,
                 name: ^name,
                 count: ^count,
                 set_aside_at: ^now,
                 set_aside_by: ^principal
               }
             ] = Findings.groups_set_aside(@anyone)

      assert %{rows: rows} = Findings.page("position_taken", key, state: :set_aside)
      assert length(rows) == count
    end

    test "leaves out the findings excepted", %{principal: principal} do
      [%{key: key, count: 3}] = Findings.groups("position_taken", @anyone)
      [kept | rest] = Findings.ids({:group, "position_taken", key})

      assert Findings.ids({:group, "position_taken", key}, except: [kept]) == rest
      assert Findings.set_aside({:group, "position_taken", key}, principal, except: [kept]) == 2
      assert Findings.ids({:group, "position_taken", key}) == [kept]
    end

    test "a kind is listed by its groups, and each act apart, latest first",
         %{principal: principal, now: now} do
      later = DateTime.add(now, 1, :day)
      [first | _] = Findings.ids({:kind, "undecodable"})

      assert Findings.set_aside({:findings, [first]}, principal, now: now) == 1
      assert Findings.set_aside({:kind, "undecodable"}, principal, now: later) == 2

      assert [^later, ^later, ^now] =
               @anyone |> Findings.groups_set_aside() |> Enum.map(& &1.set_aside_at)
    end

    test "reopening one act leaves the others set aside", %{principal: principal, now: now} do
      later = DateTime.add(now, 1, :day)
      [%{key: key}] = Findings.groups("position_taken", @anyone)
      target = {:group, "position_taken", key}
      [first | _] = Findings.ids(target)

      Findings.set_aside({:findings, [first]}, principal, now: now)
      Findings.set_aside(target, principal, now: later)

      assert Findings.reopen(target, principal, set_aside_at: later) == 2
      assert [%{set_aside_at: ^now, count: 1}] = Findings.groups_set_aside(@anyone)
      assert Findings.reopen(target, principal) == 1
      assert %{set_aside: 0} = Findings.counts()
    end

    test "reopening is attributed and timed, and setting aside again forgets it",
         %{principal: principal, now: now} do
      [id | _] = Findings.ids({:kind, "undecodable"})
      Findings.set_aside({:findings, [id]}, principal, now: now)
      later = DateTime.add(now, 60)

      assert Findings.reopen({:findings, [id]}, principal, now: later) == 1

      assert %{set_aside_at: nil, set_aside_by: nil, reopened_at: ^later, reopened_by: ^principal} =
               Repo.get!(Finding, id)

      assert Findings.set_aside({:findings, [id]}, principal) == 1
      assert %{reopened_at: nil, reopened_by: nil} = Repo.get!(Finding, id)
    end

    test "does nothing to what is set aside already, cleared or not set aside",
         %{principal: principal, now: now} do
      [id, cleared | _] = Findings.ids({:kind, "undecodable"})
      {:ok, _} = Ingest.clear_finding(cleared, principal)
      Findings.set_aside({:findings, [id]}, principal, now: now)

      assert Findings.set_aside({:findings, [id, cleared]}, principal) == 0
      assert %{set_aside_at: ^now} = Repo.get!(Finding, id)
      assert Findings.reopen({:findings, [cleared]}, principal) == 0
    end

    test "is refused without a principal by the database" do
      [id | _] = Findings.ids({:kind, "undecodable"})

      assert_raise Postgrex.Error, ~r/setting_aside_is_attributed/, fn ->
        Repo.update_all(from(f in Finding, where: f.id == ^id),
          set: [set_aside_at: DateTime.utc_now()]
        )
      end
    end

    test "leaves every count of open findings a person is shown", %{principal: principal} do
      stages = Operations.ingest().findings

      _count = Findings.set_aside({:kind, "position_taken"}, principal)

      assert Operations.ingest().findings == Map.delete(stages, :place)
      assert length(Ingest.open_findings()) == Findings.counts().open
    end
  end

  describe "spec-04 §9 a finding set aside" do
    test "stays uncleared, so its subject is not tried again until it is reopened and cleared" do
      principal = member()
      inbox = Pluteus.IngestFixtures.inbox!()
      file = arrived!("a folder/a file.bin")
      finding = found!("format_unidentifiable", file, %{}, :identify)

      assert Findings.set_aside({:findings, [finding.id]}, principal) == 1
      assert Repo.get!(Finding, finding.id).cleared_at == nil
      assert Ingest.identify_due(inbox) == []

      assert Findings.try_again({:findings, [finding.id]}, principal) == 0
      assert Findings.try_again({:kind, "format_unidentifiable"}, principal) == 0
      assert Ingest.identify_due(inbox) == []

      assert Findings.reopen({:findings, [finding.id]}, principal) == 1
      assert Ingest.identify_due(inbox) == []
      assert Findings.try_again({:findings, [finding.id]}, principal) == 1

      :ok = Pluteus.Storage.put(file.location, <<0, 1, 2, 3>>)
      on_exit(fn -> Pluteus.Storage.delete(file.location) end)
      assert [{id, :finding}] = Ingest.identify_due(inbox)
      assert id == file.id
    end

    test "is not recorded a second time by the pass that found it" do
      file = lying!("library", "a folder/a file.bin")
      detail = %{"format" => "UNKNOWN"}
      :ok = Ingest.record_undecided(file, "unread", "unclassifiable", detail)
      Findings.set_aside({:kind, "unclassifiable"}, member())

      :ok = Ingest.record_undecided(file, "unread", "unclassifiable", detail)

      assert [%{set_aside_at: %DateTime{}}] = Ingest.findings_for_acquisition(file.id)
    end

    test "is cleared with its evidence, and is then no longer set aside" do
      file = lying!("library", "a folder/a file.bin")
      found!("unclassifiable", file)
      Findings.set_aside({:kind, "unclassifiable"}, member())

      :ok = Ingest.resolve_undecided(file)

      assert Findings.counts() == %{open: 0, set_aside: 0, cleared: 1}
      assert Findings.groups_set_aside(@anyone) == []
    end
  end

  test "trying a group again clears its open findings as the person asking, as clearing each does" do
    a_mixture!()
    principal = member()
    now = ~U[2027-01-01 09:00:00.000000Z]
    [%{key: key}] = Findings.groups("position_taken", @anyone)
    [one | others] = Findings.ids({:group, "position_taken", key})

    {:ok, alone} = Ingest.clear_finding(one, principal, now)

    assert Findings.try_again({:group, "position_taken", key}, principal, now: now) == 2

    for id <- others do
      assert Map.take(Repo.get!(Finding, id), [:cleared_at, :cleared_by]) ==
               Map.take(alone, [:cleared_at, :cleared_by])
    end

    assert [%{key: ^key, count: 3}] = Findings.groups("position_taken", @anyone, state: :cleared)
  end

  describe "what is cleared" do
    test "is paged latest first, and its cursor reaches every finding once" do
      principal = member()
      now = ~U[2027-01-01 09:00:00.000000Z]

      files =
        for number <- 1..5, do: lying!("music", "An Artist/0#{number}.flac")

      for {file, number} <- Enum.with_index(files) do
        finding = found!("position_taken", file, %{}, :place)
        {:ok, _} = Ingest.clear_finding(finding.id, principal, DateTime.add(now, div(number, 2)))
      end

      found!("position_taken", hd(files), %{}, :place)

      pages = pages(&Findings.cleared(limit: 2, after: &1))

      assert Enum.map(pages, &length/1) == [2, 2, 1]
      rows = List.flatten(pages)
      assert [%{library: "music", folder: "An Artist", file: "05.flac"} | _] = rows
      assert rows |> Enum.map(& &1.finding.id) |> Enum.uniq() |> length() == 5

      cleared = Enum.map(rows, & &1.finding.cleared_at)
      assert cleared == Enum.sort(cleared, {:desc, DateTime})
    end

    test "of nothing is empty" do
      assert Findings.cleared() == %{rows: [], next: nil}
    end
  end

  defp a_mixture! do
    for number <- 1..3,
        do: found!("position_taken", lying!("music", "An Artist/#{number}.flac"), %{}, :place)

    for {path, format} <- [{"a.rar", "fmt/411"}, {"b.rar", "fmt/411"}, {"c.zip", "x-fmt/263"}],
        do: found!("undecodable", lying!("books", "a folder/#{path}"), %{"format" => format})

    for scheme <- ["isrc", "isbn"],
        do:
          found!(
            "identifier_malformed",
            lying!("music", "#{scheme}.flac"),
            %{"scheme" => scheme},
            :match
          )

    picture!("books", "An Author/A Tale.jpg")
    about!("size_disagrees", :corpus, %{corpus: "imdb"})
  end

  defp about!(kind, stage, subject) do
    Ingest.record_finding(
      Map.merge(%{stage: stage, kind: kind, permanent: false, detail: %{}}, subject)
    )
  end

  defp equated!(item, detail),
    do: about!("equated", :match, %{digital_item_id: item, detail: detail})

  defp member do
    {:ok, member} = Principals.create_principal(%{role: "member"})
    member.id
  end

  defp work(acquisition), do: Pluteus.Catalog.work_of(acquisition.digital_item_id)

  defp ids(findings), do: findings |> Enum.map(& &1.id) |> Enum.sort()

  defp pages(read, cursor \\ nil) do
    case read.(cursor) do
      %{rows: rows, next: nil} -> [rows]
      %{rows: rows, next: next} -> [rows | pages(read, next)]
    end
  end
end
