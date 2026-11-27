defmodule Pluteus.BulkTest do
  @moduledoc """
  What a person does to several holdings at once from a selection: say two are the same
  thing, name who made them, set when they were made, put them in a set, and check their
  bytes now. Each is all or nothing, and each refuses what it cannot do rather than doing
  part of it.
  """

  use Pluteus.DataCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  alias Pluteus.Bulk
  alias Pluteus.Bulk.Change
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Listening.Corrections
  alias Pluteus.Sets
  alias Pluteus.StorageFixtures
  alias Pluteus.Workers.VerifyAsset

  @profile %Profile{}
  @here "/everything?category=scan"

  defp holding!(name, category) do
    {:ok, %{work: work, manifestation: edition}} = Catalog.create_work(name)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(edition.id, name)

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        item.id,
        %{
          location: StorageFixtures.stored!("#{name}.png", StorageFixtures.png(name)),
          essence: :lossless,
          verification_interval_seconds: 90 * 86_400,
          roles: [%{role_class: :acquired, role: "original-scan"}]
        },
        "#{name}.png"
      )

    %{work: work.id, edition: edition.id, item: item.id, asset: asset.id}
  end

  describe "what a selection is held as" do
    test "each work's editions that a file carries, and none for a work holding nothing" do
      letter = holding!("Letter to Marie", "scan")
      {:ok, %{work: described}} = Catalog.create_work("A letter nobody holds")

      assert Bulk.held([letter.work, described.id]) == %{
               letter.work => [letter.edition],
               described.id => []
             }
    end
  end

  describe "spec-03 §8.3. The same thing… raises two as a member's pair" do
    test "between the one edition each is held as", %{actor: actor} do
      one = holding!("Letter to Marie", "scan")
      other = holding!("Letter to Marie, rescanned", "scan")

      {:ok, pair} = Bulk.propose(actor.id, [one.work, other.work])

      assert %Candidate{signal: :member, decision: nil} = candidate = Repo.get!(Candidate, pair)

      assert Enum.sort([candidate.left_id, candidate.right_id]) ==
               Enum.sort([one.edition, other.edition])
    end

    test "a work held as no edition, or as several, is refused saying which", %{actor: actor} do
      held = holding!("Letter to Marie", "scan")
      {:ok, %{work: described}} = Catalog.create_work("A letter nobody holds")

      assert Bulk.propose(actor.id, [held.work, described.id]) ==
               {:error, {:holds_nothing, described.id}}

      twice = holding!("Telegram", "scan")
      [expression] = Catalog.expressions_of(twice.work)
      {:ok, %{manifestation: again}} = Catalog.add_manifestation(expression.id, "Telegram, again")
      {:ok, _} = Catalog.create_digital_item(again.id, "Telegram, again")

      assert Bulk.propose(actor.id, [held.work, twice.work]) ==
               {:error, {:several_editions, twice.work}}
    end
  end

  describe "§15.2. Naming who made several at once" do
    test "is said in the words and the role of the kind they share" do
      letters = [holding!("Letter one", "scan").work, holding!("Letter two", "scan").work]
      songs = [holding!("Iron Fist", "music_recording").work]
      film = holding!("The Dig", "film").work

      assert {:ok, %{role: :author, action: "Name the hand"}} = Bulk.maker(letters)
      assert {:ok, %{role: :artist, action: "Name the artist"}} = Bulk.maker(songs)
      assert Bulk.maker([film]) == {:refused, {:no_maker, "film"}}
      assert Bulk.maker([hd(letters), hd(songs)]) == {:refused, :several_kinds}

      {:ok, %{work: unkinded}} = Catalog.create_work("Something")
      assert Bulk.maker([unkinded.id]) == {:refused, :unkinded}
    end

    test "credits each as the household's, replacing what it said before", %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, _change} =
        Bulk.name_maker(actor.id, [one.work, two.work], %{id: nil, name: "Eleanor Kregel"}, @here)

      assert Bulk.named([one.work, two.work], :author, @profile) == %{
               one.work => ["Eleanor Kregel"],
               two.work => ["Eleanor Kregel"]
             }

      {:ok, _change} =
        Bulk.name_maker(actor.id, [one.work], %{id: nil, name: "Thomas Kregel"}, @here)

      assert Bulk.named([one.work], :author, @profile) == %{one.work => ["Thomas Kregel"]}

      assert [%Credit{provenance: :local}] =
               Repo.all(from c in Credit, where: c.work_id == ^one.work and c.role == :author)
    end

    test "names music's maker as its artist", %{actor: actor} do
      song = holding!("Iron Fist", "music_recording")

      {:ok, _change} =
        Bulk.name_maker(actor.id, [song.work], %{id: nil, name: "Motörhead"}, @here)

      assert Bulk.named([song.work], :artist, @profile) == %{song.work => ["Motörhead"]}
    end
  end

  describe "§15.2. Setting a date on several at once" do
    test "dates each edition as the household's", %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, _change} = Bulk.set_date(actor.id, [one.work, two.work], " 1943-03 ", @here)

      assert Bulk.dates([one.work, two.work]) == %{one.work => "1943-03", two.work => "1943-03"}
    end

    test "a date in no form a date is stated in writes nothing", %{actor: actor} do
      one = holding!("Letter one", "scan")

      assert Bulk.set_date(actor.id, [one.work], "March 1943", @here) == {:error, :not_a_date}
      assert Bulk.dates([one.work]) == %{}
      assert Bulk.made_at(@here, 5) == []
    end

    test "a work held as no edition is refused before anything is written", %{actor: actor} do
      one = holding!("Letter one", "scan")
      {:ok, %{work: described}} = Catalog.create_work("A letter nobody holds")

      assert Bulk.set_date(actor.id, [one.work, described.id], "1943", @here) ==
               {:error, {:holds_nothing, described.id}}

      assert Corrections.date(one.work) == nil
    end
  end

  describe "§15.4. Undoing what was done to several at once" do
    test "puts back each one's own date, and withdraws a date where there was none",
         %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")
      {:ok, _change} = Bulk.set_date(actor.id, [one.work], "1941", @here)

      {:ok, change} = Bulk.set_date(actor.id, [one.work, two.work], "1943-03", @here)
      assert Bulk.dates([one.work, two.work]) == %{one.work => "1943-03", two.work => "1943-03"}

      assert Bulk.undo(actor.id, change) == {:ok, [one.work, two.work]}
      assert Bulk.dates([one.work, two.work]) == %{one.work => "1941"}
    end

    test "puts back who each was credited to, in their order and by their names",
         %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, _change} =
        Bulk.name_maker(actor.id, [one.work], %{id: nil, name: "Eleanor Kregel"}, @here)

      {:ok, change} =
        Bulk.name_maker(actor.id, [one.work, two.work], %{id: nil, name: "Thomas"}, @here)

      assert {:ok, _works} = Bulk.undo(actor.id, change)

      assert Bulk.named([one.work, two.work], :author, @profile) == %{
               one.work => ["Eleanor Kregel"]
             }

      assert Repo.all(from c in Credit, where: c.work_id == ^two.work and c.role == :author) == []
    end

    test "is refused, putting nothing back, where one was changed since", %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, change} = Bulk.set_date(actor.id, [one.work, two.work], "1943-03", @here)
      {:ok, _change} = Bulk.set_date(actor.id, [two.work], "1950", @here)

      assert Bulk.undo(actor.id, change) == {:error, {:changed_since, two.work}}
      assert Bulk.dates([one.work, two.work]) == %{one.work => "1943-03", two.work => "1950"}
    end

    test "is refused where one was recycled since", %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, change} = Bulk.set_date(actor.id, [one.work, two.work], "1943-03", @here)
      {:ok, _recycling} = Lifecycle.recycle(two.work, actor.id)

      assert Bulk.undo(actor.id, change) == {:error, {:gone, two.work}}
      assert Bulk.dates([one.work]) == %{one.work => "1943-03"}
    end

    test "is done once, and who undid it is kept", %{actor: actor} do
      one = holding!("Letter one", "scan")

      {:ok, change} = Bulk.set_date(actor.id, [one.work], "1943-03", @here)

      assert {:ok, [_one]} = Bulk.undo(actor.id, change)
      assert Bulk.undo(actor.id, change) == {:error, :undone}

      assert %Change{undone_by: undone_by, undone_at: %DateTime{}} = Repo.get!(Change, change)
      assert undone_by == actor.id
    end
  end

  describe "§15.4. What was changed together is kept against the surface it was made from" do
    test "newest first, saying what was said, to which, and whether it can be undone",
         %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, dated} = Bulk.set_date(actor.id, [one.work, two.work], "1943-03", @here)

      {:ok, named} =
        Bulk.name_maker(actor.id, [two.work], %{id: nil, name: " Eleanor Kregel "}, @here)

      {:ok, _elsewhere} = Bulk.set_date(actor.id, [one.work], "1950", "/everything")

      assert [
               %{
                 id: ^named,
                 made_by: made_by,
                 made_at: %DateTime{},
                 said: %{field: :author, value: "Eleanor Kregel"},
                 works: [two_named],
                 standing: :undoable
               },
               %{
                 id: ^dated,
                 said: %{field: :issued, value: "1943-03"},
                 works: [one_dated, two_dated],
                 standing: {:changed_since, one_changed}
               }
             ] = Bulk.made_at(@here, 5)

      assert made_by == actor.id
      assert two_named == two.work
      assert [one_dated, two_dated] == [one.work, two.work]
      assert one_changed == one.work
    end

    test "an undone change is no longer offered, and only as many as asked are",
         %{actor: actor} do
      one = holding!("Letter one", "scan")

      {:ok, first} = Bulk.set_date(actor.id, [one.work], "1941", @here)
      {:ok, second} = Bulk.set_date(actor.id, [one.work], "1942", @here)
      {:ok, third} = Bulk.set_date(actor.id, [one.work], "1943", @here)

      assert [%{id: ^third}, %{id: ^second}] = Bulk.made_at(@here, 2)

      {:ok, _works} = Bulk.undo(actor.id, third)

      assert [%{id: ^second, standing: :undoable}, %{id: ^first}] = Bulk.made_at(@here, 5)
    end
  end

  describe "§9.2's Sets. Putting several in a set" do
    test "a new set holds them in the order given", %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      {:ok, %{set: set}} =
        Bulk.add_to_set(actor.id, {:new, " Eleanor's wartime letters "}, [two.work, one.work])

      assert [%{id: ^set, name: "Eleanor's wartime letters", members: members}] =
               Sets.all(@profile)

      assert members == [two.work, one.work]
    end

    test "an existing set takes them at its end, and one already in it keeps its place",
         %{actor: actor} do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")
      three = holding!("Letter three", "scan")

      {:ok, %{set: set}} = Bulk.add_to_set(actor.id, {:new, "Letters"}, [one.work, two.work])

      assert {:ok, %{added: [three_added], already: [already]}} =
               Bulk.add_to_set(actor.id, {:set, set}, [one.work, three.work])

      assert three_added == three.work
      assert already == one.work
      assert [%{members: [first, second, third]}] = Sets.all(@profile)
      assert [first, second, third] == [one.work, two.work, three.work]
    end

    test "a release is not among the sets a person adds to", %{actor: actor} do
      song = holding!("Iron Fist", "music_recording")
      release = holding!("Iron Fist, the album", "album")
      [gathering] = Catalog.expressions_of(release.work)
      [gathered] = Catalog.expressions_of(song.work)
      {:ok, _} = Catalog.aggregate(gathering.id, gathered.id)

      assert Sets.all(@profile) == []

      {:ok, %{set: set}} =
        Bulk.add_to_set(actor.id, {:new, "Loud"}, [holding!("Ace", "music_recording").work])

      assert [%{id: ^set}] = Sets.all(@profile)
    end

    test "a work with several versions is refused, and a set named nothing is too",
         %{actor: actor} do
      song = holding!("Iron Fist", "music_recording")
      {:ok, _} = Catalog.add_expression(song.work, "Iron Fist (live)")

      assert Bulk.add_to_set(actor.id, {:new, "Loud"}, [song.work]) ==
               {:error, {:several_versions, song.work}}

      assert Bulk.add_to_set(actor.id, {:new, "  "}, [holding!("Letter", "scan").work]) ==
               {:error, :unnamed}

      assert Sets.all(@profile) == []
    end
  end

  describe "spec-03 §5. Checking several holdings' bytes now" do
    test "queues a check of every file each is held in, and says they are being checked" do
      one = holding!("Letter one", "scan")
      two = holding!("Letter two", "scan")

      assert Bulk.verify([one.work, two.work]) == 2

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: one.asset})
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: two.asset})

      assert Bulk.standing([one.work, two.work]) == %{
               one.work => :checking,
               two.work => :checking
             }
    end

    test "a finished check is announced, and the holding says what it found" do
      one = holding!("Letter one", "scan")
      :ok = Pluteus.Assets.subscribe_checked()

      assert :ok = perform_job(VerifyAsset, %{asset_id: one.asset})

      assert_receive {:checked, asset} when asset == one.asset
      assert %{state: :verified} = Bulk.standing([one.work])[one.work]
    end
  end
end
