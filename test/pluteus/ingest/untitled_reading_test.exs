defmodule Pluteus.Ingest.UntitledReadingTest do
  @moduledoc "Audiobook files that name no book: which are one reading, what it is called, and the order of its parts."

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.NarrationKey
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Playback
  alias Pluteus.Principals
  alias Pluteus.Rebuild
  alias Pluteus.Storage.Mount

  @moduletag :no_actor

  @t0 ~U[2027-01-01 12:00:00.000000Z]
  @settle 60

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    books = a_root!("books")
    more = a_root!("more")

    Application.put_env(:pluteus, Library, roots: [books, more], adopt_budget_seconds: 240)
    {:ok, member} = Principals.create_principal(%{role: "member"})

    %{books: books, more: more, member: member}
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(path) end)
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp moved!(root, from, to) do
    File.mkdir_p!(Path.dirname(Path.join(root.path, to)))
    File.rename!(Path.join(root.path, from), Path.join(root.path, to))
  end

  defp sound(opts \\ []) do
    unique = System.unique_integer([:positive, :monotonic])

    media!(
      :mp3,
      Keyword.merge([untagged: true, frequency: 200 + rem(unique, 4_000), duration: 1], opts)
    )
  end

  defp tagged(tags \\ %{}), do: sound(tags: Map.put(tags, "genre", "Audiobook"))

  defp scanned!(hour) do
    at = DateTime.add(@t0, hour, :hour)
    Adopt.pass(now: at, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(at, @settle, :second), settle_seconds: @settle)
  end

  defp audiobooks!(member, root, files, hour \\ 0) do
    for {relative, bytes} <- files, do: filed!(root, relative, bytes)
    scanned!(hour)
    said!(member)
  end

  defp said!(member) do
    undecided =
      Repo.all(
        from f in Finding,
          where: f.kind == "category_undecided" and is_nil(f.cleared_at),
          select: f.id
      )

    if undecided != [] do
      {:ok, run} = SayKind.start(member.id, "audiobook", undecided)
      until_done!()
      assert %{added: added, total: added, refused: 0} = SayKind.progress(run.id)
    end

    Place.place_due(inbox!())
  end

  defp until_done!(rounds \\ 50)
  defp until_done!(0), do: flunk("the files were still waiting after every round")

  defp until_done!(rounds) do
    case SayKind.round() do
      :done -> :ok
      _more_or_waiting -> until_done!(rounds - 1)
    end
  end

  defp untagged(paths), do: Map.new(paths, &{&1, sound()})

  defp held!(root, relative) do
    Repo.one!(
      from a in Acquisition,
        where: a.root == ^root.name and a.inbox_path == ^relative,
        where: is_nil(a.inbox_released_at)
    )
  end

  defp reading_of(root, relative), do: held!(root, relative).digital_item_id

  defp name_of(reading) do
    manifestation = Repo.get!(DigitalItem, reading).manifestation_id
    [nomen] = manifestation |> Catalog.work_of() |> Catalog.nomens_for()
    nomen.nomen_string
  end

  defp numbered_parts(reading) do
    Repo.all(
      from a in Acquisition,
        join: s in Catalog.Asset,
        on: s.id == a.id,
        where: a.digital_item_id == ^reading and is_nil(a.inbox_released_at),
        order_by: [s.part_sequence, a.id],
        select: {s.part_sequence, a.inbox_path}
    )
  end

  defp in_order(reading), do: for({_number, path} <- numbered_parts(reading), do: path)

  defp played_in_order(reading) do
    Normalize.normalize_due(fn _class -> nil end)
    {:ok, playable} = Playback.for_manifestation(Repo.get!(DigitalItem, reading).manifestation_id)

    for %{asset_id: id} <- playable.parts, do: Repo.get!(Acquisition, id).inbox_path
  end

  describe "spec-04 §6.9 files naming no book" do
    test "are the reading their folder is, whatever names they share with another folder's",
         %{books: books, member: member} do
      names = ["Track 10.mp3", "Track 2.mp3", "Track 1.mp3"]
      one = Enum.map(names, &"The Moonstone/#{&1}")
      other = Enum.map(names, &"The Woman in White/#{&1}")
      audiobooks!(member, books, untagged(one ++ other))

      moonstone = reading_of(books, "The Moonstone/Track 1.mp3")
      white = reading_of(books, "The Woman in White/Track 1.mp3")

      assert name_of(moonstone) == "The Moonstone"
      assert name_of(white) == "The Woman in White"

      in_number_order = for n <- [1, 2, 10], do: "The Moonstone/Track #{n}.mp3"
      assert in_order(moonstone) == in_number_order
      assert played_in_order(moonstone) == in_number_order
      assert [1, 2, 10] = for({number, _path} <- numbered_parts(white), do: number)
      assert Ingest.open_findings() == []
    end

    test "in folders of one name under two roots are two readings",
         %{books: books, more: more, member: member} do
      filed!(more, "The Moonstone/01.mp3", sound())
      audiobooks!(member, books, untagged(["The Moonstone/01.mp3"]))

      assert reading_of(books, "The Moonstone/01.mp3") != reading_of(more, "The Moonstone/01.mp3")
    end

    test "in a folder of the inbox are a reading apart from a root's folder of that name",
         %{books: books, member: member} do
      folder = unique_prefix()
      audiobooks!(member, books, untagged(["#{folder}/01.mp3"]))

      inbox = inbox!()
      for name <- ["02.mp3", "01.mp3"], do: drop!(inbox, "#{folder}/#{name}", tagged())
      ids = inbox |> acquire_settled!(@t0) |> acquired()
      place_all!(inbox)

      assert [reading] =
               ids |> Enum.map(&Ingest.get_acquisition!(&1).digital_item_id) |> Enum.uniq()

      assert reading != reading_of(books, "#{folder}/01.mp3")
      assert in_order_of_all(reading) == ["#{folder}/01.mp3", "#{folder}/02.mp3"]
    end

    test "are apart from files beside them that name one, and those are joined by its name",
         %{books: books, member: member} do
      audiobooks!(member, books, %{
        "One/01.mp3" => tagged(%{"album" => "The Moonstone", "track" => "1"}),
        "Two/02.mp3" => tagged(%{"album" => "the moonstone", "track" => "2"}),
        "The Moonstone/01.mp3" => sound(),
        "One/1.mp3" => sound()
      })

      named = reading_of(books, "One/01.mp3")
      assert reading_of(books, "Two/02.mp3") == named

      assert %NarrationKey{narration_digital_item_id: ^named} =
               Repo.get!(NarrationKey, "narration:the moonstone")

      readings = [
        named,
        reading_of(books, "The Moonstone/01.mp3"),
        reading_of(books, "One/1.mp3")
      ]

      assert readings == Enum.uniq(readings)
      assert name_of(reading_of(books, "One/1.mp3")) == "One"
    end

    test "in a folder for each disc are a reading for each folder",
         %{books: books, member: member} do
      audiobooks!(
        member,
        books,
        untagged(["The Moonstone/CD 1/01.mp3", "The Moonstone/CD 2/01.mp3"])
      )

      assert reading_of(books, "The Moonstone/CD 1/01.mp3") !=
               reading_of(books, "The Moonstone/CD 2/01.mp3")
    end

    test "are each a reading of their own where no name in the folder has a number",
         %{books: books, member: member} do
      audiobooks!(member, books, %{
        "Wilkie Collins/The Moonstone.mp3" => sound(),
        "Wilkie Collins/The Woman in White.mp3" => sound(),
        "Another Shelf/The Moonstone.mp3" => sound()
      })

      moonstone = reading_of(books, "Wilkie Collins/The Moonstone.mp3")
      white = reading_of(books, "Wilkie Collins/The Woman in White.mp3")
      another = reading_of(books, "Another Shelf/The Moonstone.mp3")

      assert [moonstone, white, another] == Enum.uniq([moonstone, white, another])
      assert name_of(moonstone) == "The Moonstone"
      assert name_of(white) == "The Woman in White"
    end

    test "are each a reading of their own where the folder's numbers do not begin at nought or one",
         %{books: books, member: member} do
      shelved = ["Shelf/31 The Moonstone.mp3", "Shelf/32 Kim.mp3", "Shelf/No Name.mp3"]
      alone = "Another Shelf/47 The Woman in White.mp3"
      audiobooks!(member, books, untagged([alone | shelved]))

      readings = Enum.map([alone | shelved], &reading_of(books, &1))
      assert readings == Enum.uniq(readings)

      assert Enum.map(readings, &name_of/1) ==
               ["47 The Woman in White", "31 The Moonstone", "32 Kim", "No Name"]

      for reading <- readings, do: assert([_only] = played_in_order(reading))
    end

    test "are one reading where the folder's numbers begin at nought",
         %{books: books, member: member} do
      paths = for n <- 0..2, do: "Kim/#{n}.mp3"
      audiobooks!(member, books, untagged(Enum.reverse(paths)))
      assert in_order(reading_of(books, "Kim/0.mp3")) == paths
    end

    test "are one reading whichever of them is placed first", %{books: books, member: member} do
      configured = Application.fetch_env!(:pluteus, SayKind)
      on_exit(fn -> Application.put_env(:pluteus, SayKind, configured) end)
      Application.put_env(:pluteus, SayKind, round_seconds: 0, at_once: 2)

      said = for name <- ["5", "4", "3", "2", "Kim 1"], do: "Kim/#{name}.mp3"
      audiobooks!(member, books, untagged(said))

      assert in_order(reading_of(books, "Kim/2.mp3")) == Enum.reverse(said)

      scanned = for n <- 3..1//-1, do: "Emma/#{n}.mp3"

      for path <- scanned do
        filed!(books, path, tagged())
        scanned!(1)
      end

      placed = Place.place_due(inbox!())
      assert hd(placed) == {held!(books, "Emma/3.mp3").id, :placed}
      assert in_order(reading_of(books, "Emma/1.mp3")) == Enum.reverse(scanned)
    end
  end

  describe "spec-04 §6.9 the parts of a reading its folder names" do
    test "follow the numbered ones, in the order of their names, where they have no number",
         %{books: books, member: member} do
      audiobooks!(
        member,
        books,
        untagged(["Kim/Notes.mp3", "Kim/3.mp3", "Kim/Afterword.mp3", "Kim/1.mp3", "Kim/2.mp3"])
      )

      assert in_order(reading_of(books, "Kim/1.mp3")) ==
               ["Kim/1.mp3", "Kim/2.mp3", "Kim/3.mp3", "Kim/Afterword.mp3", "Kim/Notes.mp3"]
    end

    test "are in the order of their names where two have one number, and all are played",
         %{books: books, member: member} do
      paths = for disc <- 1..2, part <- [1, 2, 10], do: "Kim/Disc #{disc} - #{part}.mp3"
      audiobooks!(member, books, untagged(Enum.reverse(paths)))

      reading = reading_of(books, "Kim/Disc 1 - 1.mp3")
      assert in_order(reading) == paths
      assert played_in_order(reading) == paths
    end

    test "take the number a tag states before the one in the name",
         %{books: books, member: member} do
      audiobooks!(member, books, %{
        "Kim/1.mp3" => tagged(%{"track" => "2"}),
        "Kim/2.mp3" => tagged(%{"track" => "1"})
      })

      assert in_order(reading_of(books, "Kim/1.mp3")) == ["Kim/2.mp3", "Kim/1.mp3"]
    end

    test "may begin at nought, and a number too long to be a part's is none",
         %{books: books, member: member} do
      audiobooks!(
        member,
        books,
        untagged(["Kim/20270101120000.mp3", "Kim/01.mp3", "Kim/00 Preface.mp3"])
      )

      assert in_order(reading_of(books, "Kim/01.mp3")) ==
               ["Kim/00 Preface.mp3", "Kim/01.mp3", "Kim/20270101120000.mp3"]
    end

    test "are in order when one arrives late, and none is lost when its number is taken",
         %{books: books, member: member} do
      audiobooks!(member, books, untagged(["Kim/01.mp3", "Kim/03.mp3"]))
      audiobooks!(member, books, untagged(["Kim/02.mp3"]), 1)

      reading = reading_of(books, "Kim/01.mp3")
      assert in_order(reading) == ["Kim/01.mp3", "Kim/02.mp3", "Kim/03.mp3"]

      audiobooks!(member, books, untagged(["Kim/02 again.mp3"]), 2)

      assert reading_of(books, "Kim/02 again.mp3") == reading
      assert [_, _, _, _] = played_in_order(reading)
    end

    test "keep their chapters in order, whenever each arrives", %{books: books, member: member} do
      spoken = fn name, seconds ->
        media!(:m4b,
          duration: seconds,
          chapters: [{name, {0, seconds * 1000}}],
          tags: %{"genre" => "Audiobook"}
        )
      end

      filed!(books, "Kim/Part 10.m4b", spoken.("Ten", 3))
      filed!(books, "Kim/Part 1.m4b", spoken.("One", 1))
      audiobooks!(member, books, %{})
      audiobooks!(member, books, %{"Kim/Part 2.m4b" => spoken.("Two", 2)}, 1)

      reading = reading_of(books, "Kim/Part 1.m4b")
      manifestation = Repo.get!(DigitalItem, reading).manifestation_id
      chapters = manifestation |> Catalog.addresses_of() |> Enum.sort_by(& &1.start_ms)

      assert ["One", "Two", "Ten"] =
               for(c <- chapters, [name] = Catalog.nomens_for(c.id), do: name.nomen_string)

      assert [0, second, third] = Enum.map(chapters, & &1.start_ms)
      assert_in_delta second, 1_000, 100
      assert_in_delta third, 3_000, 200
    end

    test "are in order however few are said at once", %{books: books, member: member} do
      configured = Application.fetch_env!(:pluteus, SayKind)
      on_exit(fn -> Application.put_env(:pluteus, SayKind, configured) end)
      Application.put_env(:pluteus, SayKind, round_seconds: 0, at_once: 1)

      paths = for name <- ["1", "2", "10", "Afterword"], do: "Kim/#{name}.mp3"
      audiobooks!(member, books, untagged(paths))

      assert in_order(reading_of(books, "Kim/1.mp3")) == paths
    end
  end

  test "spec-04 §6.9 two files naming one book and one number are both its parts",
       %{books: books, member: member} do
    audiobooks!(member, books, %{
      "One/01.mp3" => tagged(%{"album" => "Kim", "track" => "1"}),
      "Two/01.mp3" => tagged(%{"album" => "Kim", "track" => "1"})
    })

    reading = reading_of(books, "One/01.mp3")
    assert reading_of(books, "Two/01.mp3") == reading
    assert Enum.sort(played_in_order(reading)) == ["One/01.mp3", "Two/01.mp3"]
  end

  describe "spec-04 §6.9 a reading its folder names stays one" do
    setup %{books: books, member: member} do
      audiobooks!(member, books, untagged(["Kim/01.mp3", "Kim/02.mp3"]))
      %{reading: reading_of(books, "Kim/01.mp3")}
    end

    test "when everything is looked at again", %{reading: reading, member: member} do
      before = {numbered_parts(reading), Repo.all(NarrationKey)}
      scanned!(1)
      assert Place.place_due(inbox!()) == []
      assert SayKind.round() == :done
      assert SayKind.start(member.id, "audiobook", []) == {:error, :none_open}
      assert {numbered_parts(reading), Repo.all(NarrationKey)} == before
    end

    test "when its folder is moved, with the parts that arrive there, and another takes its folder",
         %{books: books, member: member, reading: reading} do
      for name <- ["01.mp3", "02.mp3"], do: moved!(books, "Kim/#{name}", "Rudyard/Kim/#{name}")
      scanned!(1)
      assert reading_of(books, "Rudyard/Kim/01.mp3") == reading

      audiobooks!(member, books, untagged(["Kim/01.mp3", "Kim/02.mp3"]), 2)
      another = reading_of(books, "Kim/01.mp3")
      assert another != reading
      assert reading_of(books, "Kim/02.mp3") == another

      audiobooks!(member, books, untagged(["Rudyard/Kim/03.mp3", "Kim/03.mp3"]), 3)
      assert in_order(reading) == for(n <- 1..3, do: "Rudyard/Kim/0#{n}.mp3")
      assert in_order(another) == for(n <- 1..3, do: "Kim/0#{n}.mp3")
    end

    test "when its first part is gone, for the parts that arrive after",
         %{books: books, member: member, reading: reading} do
      File.rm!(Path.join(books.path, "Kim/01.mp3"))
      scanned!(1)
      assert held!(books, "Kim/01.mp3").missing_since

      audiobooks!(member, books, untagged(["Kim/04.mp3"]), 2)
      assert reading_of(books, "Kim/04.mp3") == reading

      File.rm!(Path.join(books.path, "Kim/02.mp3"))
      File.rm!(Path.join(books.path, "Kim/04.mp3"))
      scanned!(3)
      audiobooks!(member, books, untagged(["Kim/Afterword.mp3"]), 4)
      assert reading_of(books, "Kim/Afterword.mp3") == reading
    end

    test "when its first part is gone and its folder is moved, for the parts that arrive there",
         %{books: books, member: member, reading: reading} do
      File.rm!(Path.join(books.path, "Kim/01.mp3"))
      moved!(books, "Kim/02.mp3", "Rudyard/Kim/02.mp3")
      scanned!(1)

      audiobooks!(member, books, untagged(["Rudyard/Kim/04.mp3", "Kim/05.mp3"]), 2)
      assert reading_of(books, "Rudyard/Kim/04.mp3") == reading
      assert reading_of(books, "Kim/05.mp3") != reading
    end

    test "when its first part is replaced, for a part that arrives with it",
         %{books: books, member: member, reading: reading} do
      filed!(books, "Kim/01.mp3", sound(duration: 3))
      audiobooks!(member, books, untagged(["Kim/03.mp3"]), 1)

      assert in_order(reading) == for(n <- 1..3, do: "Kim/0#{n}.mp3")
    end

    test "when a part's bytes are replaced, in that part's place",
         %{books: books, reading: reading} do
      filed!(books, "Kim/01.mp3", sound(duration: 3))
      scanned!(1)
      Place.place_due(inbox!())

      assert reading_of(books, "Kim/01.mp3") == reading
      assert numbered_parts(reading) == [{1, "Kim/01.mp3"}, {2, "Kim/02.mp3"}]
      assert played_in_order(reading) == ["Kim/01.mp3", "Kim/02.mp3"]
    end

    test "when a better copy of a part takes its number", %{books: books, reading: reading} do
      File.rm!(Path.join(books.path, "Kim/01.mp3"))
      spoken = %{"genre" => "Audiobook"}
      better = media!(:flac, untagged: true, tags: spoken, frequency: 880)
      filed!(books, "Kim/01.flac", better)
      scanned!(1)
      Place.place_due(inbox!())

      assert reading_of(books, "Kim/01.flac") == reading
      assert played_in_order(reading) == ["Kim/01.flac", "Kim/02.mp3"]
    end

    test "when what its documents state is recorded again", %{books: books, reading: reading} do
      assert Place.restate(held!(books, "Kim/01.mp3"), %{"title" => "A chapter"}) == :restated
      assert name_of(reading) == "Kim"
      assert reading_of(books, "Kim/01.mp3") == reading
    end

    test "when everything is placed again from nothing", %{books: books} do
      Rebuild.clear!()
      Rebuild.place_all!()

      reading = reading_of(books, "Kim/01.mp3")
      assert name_of(reading) == "Kim"
      assert numbered_parts(reading) == [{1, "Kim/01.mp3"}, {2, "Kim/02.mp3"}]
    end
  end

  test "spec-04 §6.9 a file that is a reading of its own stays it when its bytes are replaced and when it is moved",
       %{books: books, member: member} do
    audiobooks!(member, books, untagged(["Collins/The Moonstone.mp3"]))
    reading = reading_of(books, "Collins/The Moonstone.mp3")

    moved!(books, "Collins/The Moonstone.mp3", "Wilkie Collins/The Moonstone.mp3")
    scanned!(1)
    assert reading_of(books, "Wilkie Collins/The Moonstone.mp3") == reading

    filed!(books, "Wilkie Collins/The Moonstone.mp3", sound(duration: 3))
    scanned!(2)
    Place.place_due(inbox!())
    assert reading_of(books, "Wilkie Collins/The Moonstone.mp3") == reading

    audiobooks!(member, books, untagged(["Collins/The Moonstone.mp3"]), 3)
    assert reading_of(books, "Collins/The Moonstone.mp3") != reading
  end

  defp in_order_of_all(reading) do
    Repo.all(
      from a in Acquisition,
        join: s in Catalog.Asset,
        on: s.id == a.id,
        where: a.digital_item_id == ^reading,
        order_by: s.part_sequence,
        select: a.inbox_path
    )
  end
end
