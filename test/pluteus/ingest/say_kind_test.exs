defmodule Pluteus.Ingest.SayKindTest do
  @moduledoc "What a person says undecided files are: what may be said, how it is carried out, and what it outlasts."

  use Pluteus.DataCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Expression
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Rebuild
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError
  alias Pluteus.Workers.SayKinds

  @moduletag :no_actor

  @t0 ~U[2027-01-01 12:00:00.000000Z]
  @settle 60

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    books = a_root!("books")
    configure([books])
    {:ok, member} = Principals.create_principal(%{role: "member"})

    %{books: books, member: member}
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)
    mount!(path)
    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp mount!(path) do
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
  end

  defp configure(roots),
    do: Application.put_env(:pluteus, Library, roots: roots, adopt_budget_seconds: 240)

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp book(name), do: epub(package([{name, ~s(id="#{name}")}]))

  defp scanned!(hour \\ 0) do
    at = DateTime.add(@t0, hour, :hour)
    Adopt.pass(now: at, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(at, @settle, :second), settle_seconds: @settle)
  end

  defp filed_and_placed!(root, files) do
    for {relative, bytes} <- files, do: filed!(root, relative, bytes)
    scanned!()
    Place.place_due(inbox!())
    :ok
  end

  defp held!(relative) do
    Repo.one!(
      from a in Acquisition,
        where: a.inbox_path == ^relative and is_nil(a.inbox_released_at) and not is_nil(a.root)
    )
  end

  defp finding!(relative), do: open_finding!(held!(relative).id)

  defp open_finding!(acquisition_id) do
    Repo.one!(
      from f in Finding,
        where: f.acquisition_id == ^acquisition_id and f.kind == "category_undecided",
        where: is_nil(f.cleared_at)
    )
  end

  defp findings!(paths), do: Enum.map(paths, &finding!(&1).id)

  defp say!(member, kind, paths) do
    {:ok, run} = SayKind.start(member.id, kind, findings!(paths))
    done!()
    SayKind.progress(run.id)
  end

  defp done!(rounds \\ 20)
  defp done!(0), do: flunk("the files were still waiting after every round")

  defp done!(rounds) do
    case SayKind.round() do
      :done -> :ok
      _more_or_waiting -> done!(rounds - 1)
    end
  end

  defp manifestation_of(relative),
    do: Repo.get!(DigitalItem, held!(relative).digital_item_id).manifestation_id

  defp work_of(relative), do: Catalog.work_of(manifestation_of(relative))

  defp cover_of(relative),
    do: Cover.for_manifestation(manifestation_of(relative), work_of(relative))

  defp described_by(relative),
    do: relative |> manifestation_of() |> Catalog.associated("cover-art-of") |> Enum.sort()

  defp category_of(relative),
    do: Catalog.category_of(work_of(relative), Place.category_scheme())

  defp refusals(run), do: for(r <- SayKind.refused(run.id, limit: 100), do: {r.path, r.reason})

  defp together_as_one_work!(one, other) do
    work = work_of(one)
    from = work_of(other)

    Actor.as(Principals.system!().id, fn ->
      Repo.update_all(from(x in Expression, where: x.work_id == ^from), set: [work_id: work])
    end)
  end

  describe "what may be said" do
    test "spec-04 §6.3 the kinds offered are the registry's for what the files are made of",
         %{books: books} do
      filed_and_placed!(books, %{
        "The Moonstone.jpg" => media!(:jpeg),
        "The Moonstone.png" => media!(:png),
        "The Moonstone.mp3" => media!(:mp3, untagged: true)
      })

      [jpeg, png, mp3] =
        findings!(["The Moonstone.jpg", "The Moonstone.png", "The Moonstone.mp3"])

      assert SayKind.kinds([jpeg, png]) == ["cover_art", "photograph", "scan", "document"]
      assert "audiobook" in SayKind.kinds([mp3])
      refute "cover_art" in SayKind.kinds([mp3])
      assert SayKind.kinds([jpeg, mp3]) == []
      assert SayKind.kinds([]) == []
    end

    test "a kind the files cannot be is not started, nor is anything of files already decided",
         %{books: books, member: member} do
      filed_and_placed!(books, %{"The Moonstone.jpg" => media!(:jpeg)})
      finding = finding!("The Moonstone.jpg")

      assert SayKind.start(member.id, "audiobook", [finding.id]) == {:error, :not_sayable}
      assert SayKind.start(member.id, "nothing known", [finding.id]) == {:error, :not_sayable}

      {:ok, _cleared} = Ingest.clear_finding(finding.id, member.id)
      assert SayKind.start(member.id, "photograph", [finding.id]) == {:error, :none_open}
      assert SayKind.start(member.id, "photograph", []) == {:error, :none_open}
      assert SayKind.runs(10) == []
    end
  end

  describe "saying what a file is" do
    test "spec-04 §6.3 the file is placed as what was said, by the person who said it",
         %{books: books, member: member} do
      picture = "Letters/envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      finding = finding!(picture)

      assert %{total: 1, added: 1, refused: 0, left: 0, state: :finished} =
               say!(member, "scan", [picture])

      held = held!(picture)
      assert held.state == :placed
      assert held.said_kind == "scan"
      assert held.said_by == member.id
      assert category_of(picture) == "scan"

      assert [%{provenance: :local}] = Catalog.categories_of(work_of(picture))
      assert %Finding{cleared_by: by} = Repo.reload!(finding)
      assert by == member.id
      assert File.exists?(Path.join(books.path, picture))
    end

    test "a sound file said to be an audiobook is placed as one", %{books: books, member: member} do
      reading = "Wilkie Collins/The Moonstone.mp3"
      filed_and_placed!(books, %{reading => media!(:mp3, untagged: true)})

      assert %{added: 1} = say!(member, "audiobook", [reading])
      assert category_of(reading) == "audiobook"
    end

    test "a file in the inbox is taken and placed by the passes that take and place it",
         %{member: member} do
      inbox = inbox!()
      picture = "#{unique_prefix()}/envelope.jpg"
      drop!(inbox, picture, media!(:jpeg))
      acquire_settled!(inbox, @t0)
      [waiting] = Ingest.acquisitions_from(picture)

      {:ok, run} = SayKind.start(member.id, "photograph", [open_finding!(waiting.id).id])
      assert SayKind.round() in [:more, :waiting]
      assert %{added: 0, state: :running} = SayKind.progress(run.id)
      assert File.exists?(Path.join(inbox, picture))

      pass!(inbox, DateTime.add(@t0, 1, :hour))
      cleanup(waiting.id)
      refute File.exists?(Path.join(inbox, picture))
      Place.place_due(inbox)

      assert SayKind.round() == :done
      assert %{added: 1, state: :finished} = SayKind.progress(run.id)
      assert Ingest.get_acquisition!(waiting.id).category == "photograph"
    end

    test "a file gone before its turn is refused and nothing is placed",
         %{books: books, member: member} do
      picture = "envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      finding = finding!(picture)
      {:ok, run} = SayKind.start(member.id, "scan", [finding.id])

      File.rm!(Path.join(books.path, picture))
      scanned!(1)
      done!()

      assert refusals(run) == [{picture, "gone"}]
      assert %{added: 0, refused: 1, state: :finished} = SayKind.progress(run.id)
    end

    test "a file whose evidence decided it before its turn is refused", context do
      %{books: books, member: member} = context
      picture = "envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      {:ok, run} = SayKind.start(member.id, "scan", findings!([picture]))
      {:ok, _} = Ingest.clear_finding(finding!(picture).id, member.id)

      done!()
      assert refusals(run) == [{picture, "no_longer_open"}]
      assert held!(picture).said_kind == nil
    end

    test "a file in a folder something is still arriving in waits, and is added once it has",
         %{books: books, member: member} do
      picture = "Letters/envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      {:ok, run} = SayKind.start(member.id, "scan", findings!([picture]))
      filed!(books, "Letters/letter.jpg", media!(:jpeg, size: "80x60"))

      assert SayKind.round() == :waiting
      assert %{added: 0, refused: 0, state: :running} = SayKind.progress(run.id)
      assert held!(picture).said_kind == nil

      scanned!(1)
      assert SayKind.round() == :done
      assert %{added: 1} = SayKind.progress(run.id)
    end

    test "a file in a folder holding one that cannot be read is refused", context do
      %{books: books, member: member} = context
      picture = "Letters/envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      filed!(books, "Letters/letter.jpg", media!(:jpeg, size: "80x60"))

      Ingest.record_finding(%{
        stage: :acquire,
        kind: "library_file_unreadable",
        permanent: false,
        detail: %{},
        location: "library:books:Letters/letter.jpg"
      })

      run = say!(member, "scan", [picture])
      assert refusals(run) == [{picture, "unreadable_beside"}]
      assert finding!(picture)
    end

    test "a file a document beside it speaks for is refused while it cannot be read, and is what was said once it can",
         %{books: books, member: member} do
      picture = "Letters/envelope.jpg"
      document = "Letters/envelope.nfo"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      filed!(books, document, "<movie><title>Unclosed")
      scanned!(1)

      run = say!(member, "scan", [picture])
      assert [{^picture, "document_beside_unreadable"}] = refusals(run)

      assert [%Finding{kind: "document_beside_unreadable", id: id}] =
               Enum.filter(Ingest.open_findings(), &(&1.acquisition_id == held!(picture).id))

      assert [%{finding_id: ^id}] = SayKind.refused(run.id, limit: 1)

      filed!(books, document, "<movie><title>A letter to Ada</title></movie>")
      scanned!(2)
      Place.place_due(inbox!())
      assert category_of(picture) == "scan"
    end

    test "nothing is said of the files of a root that is not mounted, and the round names it",
         %{books: books, member: member} do
      picture = "envelope.jpg"
      filed_and_placed!(books, %{picture => media!(:jpeg)})
      {:ok, run} = SayKind.start(member.id, "scan", findings!([picture]))
      File.rm_rf!(Path.join(books.path, ".pluteus"))

      assert_raise NotMountedError, ~r/books/, fn -> SayKind.round() end
      assert %{added: 0, refused: 0, state: :running} = SayKind.progress(run.id)
      assert finding!(picture)

      mount!(books.path)
      done!()
      assert %{added: 1} = SayKind.progress(run.id)
    end

    @tag :capture_log
    test "a file whose placing raises fails the round, the files after it are added, and the next scan ends the run",
         %{books: books, member: member} do
      [first, second] = pictures = ["a.jpg", "b.jpg"]

      filed_and_placed!(books, %{
        first => media!(:jpeg),
        second => media!(:jpeg, size: "80x60")
      })

      {:ok, run} = SayKind.start(member.id, "scan", findings!(pictures))
      File.write!(Path.join(books.path, first), "other bytes")

      assert_raise RuntimeError, ~r/changed in its library root/, fn -> SayKind.round() end

      assert %{added: 1, refused: 0, state: :running} = SayKind.progress(run.id)
      assert held!(second).state == :placed
      assert held!(first).state == :identified

      filed!(books, first, media!(:jpeg, size: "100x60"))
      scanned!(1)
      assert SayKind.round() == :done
      assert %{added: 1, refused: 1, state: :finished} = SayKind.progress(run.id)
      assert [{^first, "gone"}] = refusals(run)

      Place.place_due(inbox!())
      assert category_of(first) == "scan"
    end
  end

  describe "many files at once" do
    setup %{books: books} do
      pictures = for n <- 1..7, do: "Letters/page #{n}.jpg"

      filed_and_placed!(
        books,
        Map.new(Enum.with_index(pictures, 1), fn {path, n} ->
          {path, media!(:jpeg, size: "#{60 + 2 * n}x48")}
        end)
      )

      %{pictures: pictures}
    end

    test "a run goes on where an interrupted one left off, and says nothing twice",
         %{member: member, pictures: pictures} do
      SayKind.subscribe()
      {:ok, %{id: id} = run} = SayKind.start(member.id, "scan", findings!(pictures))
      assert_enqueued(worker: SayKinds)
      assert_receive {:said_kind, ^id}
      assert %{total: 7, added: 0, state: :running, kind: "scan"} = run

      assert {:snooze, 1} = one_batch_of(3, fn -> perform_job(SayKinds, %{}) end)
      assert %{added: 3, state: :running} = SayKind.progress(id)
      assert_receive {:said_kind, ^id}

      assert :ok = perform_job(SayKinds, %{})
      assert %{added: 7, refused: 0, left: 0, state: :finished} = SayKind.progress(id)
      assert SayKind.round() == :done

      works = Enum.map(pictures, &work_of/1)
      assert works == Enum.uniq(works)
      assert [%{id: ^id}] = SayKind.runs(10)
    end

    test "starting what is already being said returns its run, and another kind is refused",
         %{member: member, pictures: pictures} do
      findings = findings!(pictures)
      {:ok, %{id: id}} = SayKind.start(member.id, "scan", findings)
      assert {:ok, %{id: ^id, total: 7}} = SayKind.start(member.id, "scan", findings)
      assert {:ok, %{id: ^id}} = SayKind.start(member.id, "scan", Enum.take(findings, 2))

      assert SayKind.start(member.id, "photograph", findings) == {:error, {:underway, [id]}}

      done!()
      assert SayKind.start(member.id, "scan", findings) == {:error, :none_open}
      assert [%{id: ^id, added: 7}] = SayKind.runs(10)
    end

    test "a start naming some files already being said takes only the others",
         %{member: member, pictures: pictures} do
      findings = findings!(pictures)
      {:ok, _first} = SayKind.start(member.id, "scan", Enum.take(findings, 2))
      assert {:ok, second} = SayKind.start(member.id, "photograph", findings)
      assert second.total == 5
      done!()
      assert %{added: 5} = SayKind.progress(second.id)

      assert Enum.map(pictures, &category_of/1) |> Enum.frequencies() == %{
               "scan" => 2,
               "photograph" => 5
             }
    end

    test "stopping leaves what was added added, and the rest undecided",
         %{member: member, pictures: pictures} do
      {:ok, %{id: id}} = SayKind.start(member.id, "scan", findings!(pictures))
      one_batch_of(3, fn -> perform_job(SayKinds, %{}) end)

      assert :ok = SayKind.stop(id)
      assert %{added: 3, left: 4, refused: 0, total: 7, state: :stopped} = SayKind.progress(id)
      assert SayKind.round() == :done

      {added, left} = Enum.split_with(pictures, &(held!(&1).state == :placed))
      assert [_, _, _] = added
      assert [_, _, _, _] = findings!(left)
      assert Enum.all?(left, &(held!(&1).said_kind == nil))

      assert {:ok, again} = SayKind.start(member.id, "scan", findings!(left))
      assert again.total == 4
      assert :ok = SayKind.stop(again.id)
      assert :ok = SayKind.stop(again.id)
      assert %{left: 4} = SayKind.progress(again.id)
    end
  end

  defp one_batch_of(count, fun) do
    configured = Application.fetch_env!(:pluteus, SayKind)
    Application.put_env(:pluteus, SayKind, round_seconds: 0, at_once: count)

    try do
      fun.()
    after
      Application.put_env(:pluteus, SayKind, configured)
    end
  end

  describe "spec-04 §4.6 a picture a person says is a cover" do
    test "is the cover of the book it is named after", %{books: books, member: member} do
      picture = "Wilkie Collins/The Moonstone.jpg"

      filed_and_placed!(books, %{
        "Wilkie Collins/The Moonstone.epub" => book("moonstone"),
        "Wilkie Collins/The Woman in White.epub" => book("white"),
        picture => media!(:jpeg)
      })

      assert cover_of("Wilkie Collins/The Moonstone.epub") == nil
      assert %{added: 1} = say!(member, "cover_art", [picture])

      assert held!(picture).companion_kind == "cover_art"
      assert category_of(picture) == "cover_art"
      assert cover_of("Wilkie Collins/The Moonstone.epub") == manifestation_of(picture)
      assert cover_of("Wilkie Collins/The Woman in White.epub") == nil
      assert Ingest.open_findings() == []
    end

    test "is the cover of every holding of its name, each a work of its own",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "The Moonstone.epub" => book("moonstone"),
        "The Moonstone.pdf" => pdf(),
        "The Moonstone.jpg" => media!(:jpeg)
      })

      assert work_of("The Moonstone.epub") != work_of("The Moonstone.pdf")
      assert %{added: 1} = say!(member, "cover_art", ["The Moonstone.jpg"])

      cover = manifestation_of("The Moonstone.jpg")
      assert cover_of("The Moonstone.epub") == cover
      assert cover_of("The Moonstone.pdf") == cover
    end

    test "is the cover of every edition of its name where they are one work",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "The Moonstone.epub" => book("moonstone"),
        "The Moonstone.pdf" => pdf(),
        "The Moonstone.jpg" => media!(:jpeg)
      })

      together_as_one_work!("The Moonstone.epub", "The Moonstone.pdf")
      assert %{added: 1} = say!(member, "cover_art", ["The Moonstone.jpg"])

      assert described_by("The Moonstone.jpg") ==
               Enum.sort([
                 manifestation_of("The Moonstone.epub"),
                 manifestation_of("The Moonstone.pdf")
               ])
    end

    test "is the cover of the book of its name though a copy beside it could not be decoded",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "The Moonstone.epub" => book("moonstone"),
        "The Moonstone.lit" => undecodable(4_000),
        "The Moonstone.jpg" => media!(:jpeg)
      })

      assert held!("The Moonstone.lit").state == :stored
      assert %{added: 1} = say!(member, "cover_art", ["The Moonstone.jpg"])
      assert cover_of("The Moonstone.epub") == manifestation_of("The Moonstone.jpg")
    end

    test "is named after a book whatever its name's encoding, and under a longer name of its own",
         %{books: books, member: member} do
      composed = String.normalize("Café Müller", :nfc)
      decomposed = String.normalize("Café Müller", :nfd)
      assert composed != decomposed

      filed_and_placed!(books, %{
        "#{composed}.epub" => book("cafe"),
        "#{decomposed}.jpg" => media!(:jpeg),
        "Vol. 1.epub" => book("one"),
        "Vol. 1.front.jpg" => media!(:jpeg, size: "80x60"),
        "Vol.epub" => book("none")
      })

      assert %{added: 2} =
               say!(member, "cover_art", ["#{decomposed}.jpg", "Vol. 1.front.jpg"])

      assert cover_of("#{composed}.epub") == manifestation_of("#{decomposed}.jpg")
      assert cover_of("Vol. 1.epub") == manifestation_of("Vol. 1.front.jpg")
      assert cover_of("Vol.epub") == nil
    end

    test "is refused where its book has a cover, and keeps its finding",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "One/The Moonstone.epub" => book("moonstone"),
        "One/cover.jpg" => media!(:jpeg, size: "80x60"),
        "One/The Moonstone.jpg" => media!(:jpeg)
      })

      assert cover_of("One/The Moonstone.epub") == nil
      Place.link_companions("books", "One")
      link!("One/cover.jpg", "One/The Moonstone.epub")

      finding = finding!("One/The Moonstone.jpg")
      run = say!(member, "cover_art", ["One/The Moonstone.jpg"])

      assert %{added: 0, refused: 1, state: :finished} = run

      assert [%{reason: "covered", root: "books", finding_id: id}] =
               SayKind.refused(run.id, limit: 10)

      assert id == finding.id
      assert SayKind.refusals(run.id) == %{"covered" => 1}
      assert Repo.reload!(finding).cleared_at == nil
      assert held!("One/The Moonstone.jpg").said_kind == nil
    end

    test "is refused where another picture of its name was added first",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "The Moonstone.epub" => book("moonstone"),
        "The Moonstone.jpg" => media!(:jpeg),
        "The Moonstone.png" => media!(:png)
      })

      run = say!(member, "cover_art", ["The Moonstone.jpg", "The Moonstone.png"])
      assert %{added: 1, refused: 1} = run
      assert refusals(run) == [{"The Moonstone.png", "covered"}]
      assert cover_of("The Moonstone.epub") == manifestation_of("The Moonstone.jpg")
      assert SayKind.kinds(findings!(["The Moonstone.png"])) != []
    end

    test "named after no book is the cover of the only holding of its folder",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "One/The Moonstone.epub" => book("moonstone"),
        "One/scan0001.jpg" => media!(:jpeg),
        "One/scan0002.jpg" => media!(:jpeg, size: "80x60")
      })

      assert %{added: 1} = say!(member, "cover_art", ["One/scan0001.jpg"])
      assert cover_of("One/The Moonstone.epub") == manifestation_of("One/scan0001.jpg")
    end

    test "named after no book is refused where its folder holds several, or none",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "Two/The Moonstone.epub" => book("moonstone"),
        "Two/The Woman in White.epub" => book("white"),
        "Two/scan0001.jpg" => media!(:jpeg),
        "None/scan0002.jpg" => media!(:jpeg, size: "80x60"),
        "None/scan0002.png" => media!(:png)
      })

      run = say!(member, "cover_art", ["Two/scan0001.jpg", "None/scan0002.jpg"])

      assert Enum.sort(refusals(run)) == [
               {"None/scan0002.jpg", "no_holding"},
               {"Two/scan0001.jpg", "several_holdings"}
             ]

      assert [_, _] = findings!(["Two/scan0001.jpg", "None/scan0002.jpg"])
    end

    test "named after a file that is no holding is refused, and is no other book's cover",
         %{books: books, member: member} do
      filed_and_placed!(books, %{
        "One/The Moonstone.lit" => undecodable(4_000),
        "One/The Woman in White.epub" => book("white"),
        "One/The Moonstone.jpg" => media!(:jpeg)
      })

      run = say!(member, "cover_art", ["One/The Moonstone.jpg"])
      assert refusals(run) == [{"One/The Moonstone.jpg", "holding_not_added"}]
      assert cover_of("One/The Woman in White.epub") == nil
    end

    test "named after a book in the recycle bin is refused", %{books: books, member: member} do
      filed_and_placed!(books, %{
        "One/The Moonstone.epub" => book("moonstone"),
        "One/The Woman in White.epub" => book("white"),
        "One/The Moonstone.jpg" => media!(:jpeg)
      })

      Actor.as(member.id, fn ->
        {:ok, _} = Lifecycle.recycle(work_of("One/The Moonstone.epub"), member.id)
      end)

      run = say!(member, "cover_art", ["One/The Moonstone.jpg"])
      assert refusals(run) == [{"One/The Moonstone.jpg", "no_holding"}]
    end

    test "is the cover of a book of its name placed after it too", %{books: books, member: member} do
      filed_and_placed!(books, %{
        "The Moonstone.epub" => book("moonstone"),
        "The Moonstone.jpg" => media!(:jpeg)
      })

      assert %{added: 1} = say!(member, "cover_art", ["The Moonstone.jpg"])

      filed!(books, "The Moonstone.pdf", pdf())
      filed!(books, "The Woman in White.epub", book("white"))
      scanned!(1)
      Place.place_due(inbox!())

      assert cover_of("The Moonstone.pdf") == manifestation_of("The Moonstone.jpg")
      assert cover_of("The Moonstone.epub") == manifestation_of("The Moonstone.jpg")
      assert cover_of("The Woman in White.epub") == nil
    end
  end

  defp link!(cover, described) do
    Actor.as(Principals.system!().id, fn ->
      Catalog.associate(
        manifestation_of(cover),
        manifestation_of(described),
        "cover-art-of",
        :automatic
      )
    end)
  end

  describe "spec-04 §6.3 what a person said of a file stands" do
    setup %{books: books, member: member} do
      filed_and_placed!(books, %{
        "Letters/The Moonstone.epub" => book("moonstone"),
        "Letters/The Moonstone.jpg" => media!(:jpeg),
        "Letters/envelope.jpg" => media!(:jpeg, size: "80x60")
      })

      assert %{added: 1} = say!(member, "scan", ["Letters/envelope.jpg"])
      assert %{added: 1} = say!(member, "cover_art", ["Letters/The Moonstone.jpg"])
      :ok
    end

    defp stands! do
      assert category_of("Letters/envelope.jpg") == "scan"
      assert held!("Letters/envelope.jpg").said_kind == "scan"
      assert category_of("Letters/The Moonstone.jpg") == "cover_art"

      assert cover_of("Letters/The Moonstone.epub") ==
               manifestation_of("Letters/The Moonstone.jpg")

      said = for name <- ["envelope", "The Moonstone"], do: held!("Letters/#{name}.jpg").id
      assert Enum.filter(Ingest.open_findings(), &(&1.acquisition_id in said)) == []
    end

    test "after a scan of the library, and when a file arrives beside it", %{books: books} do
      before = {held!("Letters/envelope.jpg").id, held!("Letters/The Moonstone.jpg").id}
      scanned!(1)
      stands!()

      filed!(books, "Letters/The Woman in White.epub", book("white"))
      filed!(books, "Letters/movie.nfo", "<movie><title>A film</title></movie>")
      scanned!(2)
      Place.place_due(inbox!())

      stands!()
      assert before == {held!("Letters/envelope.jpg").id, held!("Letters/The Moonstone.jpg").id}
    end

    test "after what its documents state is recorded again", %{books: books} do
      filed!(books, "Letters/album.nfo", "<album><title>Letters</title></album>")
      scanned!(1)
      envelope = held!("Letters/envelope.jpg")

      {:ok, %{fields: fields}} =
        Sidecar.evidence(Library.root!("books"), "Letters/envelope.jpg")

      assert Place.restate(envelope, fields) == :restated
      Place.place_due(inbox!())
      stands!()
    end

    test "after the registry comes to name it a companion" do
      moved =
        "Letters/envelope.jpg"
        |> held!()
        |> Ecto.Changeset.change(inbox_path: "Letters/folder.jpg")
        |> Repo.update!()

      assert Place.recognize_companion(moved) == :corrected
      assert category_of("Letters/folder.jpg") == "scan"
    end

    test "after the file is moved", %{books: books} do
      cover = held!("Letters/The Moonstone.jpg")
      envelope = held!("Letters/envelope.jpg")

      for name <- ["The Moonstone.epub", "The Moonstone.jpg", "envelope.jpg"] do
        File.mkdir_p!(Path.join(books.path, "Moved"))

        File.rename!(
          Path.join(books.path, "Letters/#{name}"),
          Path.join(books.path, "Moved/#{name}")
        )
      end

      scanned!(1)

      assert held!("Moved/The Moonstone.jpg").id == cover.id
      assert held!("Moved/envelope.jpg").id == envelope.id
      assert category_of("Moved/envelope.jpg") == "scan"
      assert cover_of("Moved/The Moonstone.epub") == manifestation_of("Moved/The Moonstone.jpg")
      assert Ingest.open_findings() == []
    end

    test "after the file's bytes are replaced by others of the same class",
         %{books: books, member: member} do
      cover = held!("Letters/The Moonstone.jpg")
      envelope = held!("Letters/envelope.jpg")
      filed!(books, "Letters/The Moonstone.jpg", media!(:jpeg, size: "160x120"))
      filed!(books, "Letters/envelope.jpg", media!(:png, size: "200x120"))

      scanned!(1)
      Place.place_due(inbox!())

      assert held!("Letters/The Moonstone.jpg").id != cover.id
      assert held!("Letters/envelope.jpg").id != envelope.id
      assert held!("Letters/envelope.jpg").said_by == member.id
      stands!()
    end

    test "but not of other bytes that cannot be what was said", %{books: books} do
      filed!(books, "Letters/envelope.jpg", book("posing"))
      scanned!(1)
      Place.place_due(inbox!())

      held = held!("Letters/envelope.jpg")
      assert held.category == "ebook"
      assert held.said_kind == nil
      assert held.said_by == nil
    end

    test "after everything is placed again from nothing" do
      Rebuild.clear!()
      assert held!("Letters/envelope.jpg").state == :stored
      Rebuild.place_all!()
      stands!()
    end
  end

  test "spec-04 §4.6 a picture named as a cover still waits for its folder and describes its release",
       %{books: books, member: member} do
    filed_and_placed!(books, %{
      "One/The Moonstone.epub" => book("moonstone"),
      "One/cover.jpg" => media!(:jpeg),
      "One/envelope.jpg" => media!(:jpeg, size: "80x60")
    })

    assert cover_of("One/The Moonstone.epub") == nil
    assert %{added: 1} = say!(member, "document", ["One/envelope.jpg"])

    assert [%Finding{kind: "companion_describes_several_releases"}] = Ingest.open_findings()
    assert cover_of("One/The Moonstone.epub") == nil
  end
end
