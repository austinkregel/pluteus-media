defmodule Pluteus.StorageServicesTest do
  @moduledoc "What a storage service is given, and what is recorded of its reports."

  use Pluteus.DataCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Administration
  alias Pluteus.Assets
  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Reading
  alias Pluteus.StorageServices.Service

  @settle 60
  @padding 4 * 1_048_576

  setup do
    for key <- [Library, Adopt] do
      configured = Application.fetch_env!(:pluteus, key)
      on_exit(fn -> Application.put_env(:pluteus, key, configured) end)
    end

    music = a_root!("music")
    films = a_root!("films")
    configured = Application.fetch_env!(:pluteus, Library)
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [music, films]))

    %{music: music, films: films}
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    on_exit(fn -> File.rm_rf!(path) end)

    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp a_large_track(track, padding \\ @padding) do
    tags = %{"album" => "An Album", "album_artist" => "An Artist", "track" => "#{track}"}
    media!(:flac, tags: tags) <> :crypto.strong_rand_bytes(padding)
  end

  defp place_all! do
    now = DateTime.utc_now()
    Adopt.pass(now: now, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(now, @settle), settle_seconds: @settle)
    Place.place_due(inbox!())
    :ok
  end

  defp placed!(root, relative, bytes) do
    filed!(root, relative, bytes)
    place_all!()
    Repo.get_by!(Acquisition, root: root.name, inbox_path: relative)
  end

  defp claimed!(service, now \\ DateTime.utc_now()) do
    {:ok, given} = StorageServices.claim(service, service.roots, now)
    given
  end

  defp later(seconds), do: DateTime.add(DateTime.utc_now(), seconds)

  defp undigested?(id),
    do: Repo.get!(Asset, id).digest == nil and Assets.verifications_of(id) == []

  describe "joining" do
    test "spec-11 §8.3 a new key waits, with the code derived from it" do
      key = String.duplicate("A", 43)
      service = a_waiting_service!(["music"], key)

      assert service.code == "Y26L-ZRKD"
      assert StorageServices.standing(service) == :waiting
      assert StorageServices.admit(key) == {:error, :waiting}
      assert StorageServices.admit(a_key()) == {:error, :unknown}
    end

    test "a waiting service that asks again is one request, with what it says now" do
      key = a_key()
      service = a_waiting_service!(["music"], key)
      again = a_waiting_service!(["music", "films"], key)

      assert again.id == service.id
      assert Repo.get!(Service, service.id).roots == ["music", "films"]
      assert Repo.aggregate(Service, :count) == 1
    end

    test "spec-11 §8.7 no column holds the key" do
      key = a_key()
      a_waiting_service!(["music"], key)

      assert %{rows: [[row]]} = Repo.query!("SELECT s::text FROM storage_services s")
      refute row =~ key
    end

    test "spec-11 §8.6 a sixth waiting request is refused, and one unheard for an hour is forgotten" do
      for _service <- 1..5, do: a_waiting_service!(["music"])
      approved = Repo.one!(from s in Service, order_by: s.id, limit: 1)
      asking = a_key()

      assert {:error, :too_many_waiting} = StorageServices.join(asking, said(["music"]))
      assert {:ok, _service} = StorageServices.join(asking, said(["music"]), later(3_601))
      assert Repo.get(Service, approved.id) == nil
    end

    test "an approved service is not forgotten and takes no waiting place" do
      key = a_key()
      service = an_approved_service!(["music"], key)
      for _service <- 1..5, do: a_waiting_service!(["music"])

      assert {:ok, _service} = StorageServices.join(a_key(), said(["music"]), later(7_200))
      assert {:ok, %Service{id: id}} = StorageServices.admit(key)
      assert id == service.id
    end

    test "a name with control characters, and folders that are not names, are refused" do
      assert {:error, %Ecto.Changeset{}} =
               StorageServices.join(a_key(), %{said(["music"]) | name: "nas\e[2J"})

      assert {:error, %Ecto.Changeset{}} = StorageServices.join(a_key(), said([%{}]))
      assert {:error, %Ecto.Changeset{}} = StorageServices.join(a_key(), said(nil))

      many = List.duplicate("music", 101)
      assert {:error, %Ecto.Changeset{}} = StorageServices.join(a_key(), said(many))
      refute Repo.exists?(Service)
    end
  end

  describe "deciding" do
    test "spec-11 §8.4 a Member neither approves nor revokes, and the attempts are audited",
         %{actor: member} do
      waiting = a_waiting_service!(["music"])

      assert {:error, :not_permitted} =
               Administration.approve_storage_service(member, waiting.id)

      assert {:error, :not_permitted} = Administration.revoke_storage_service(member, waiting.id)
      assert StorageServices.standing(Repo.reload!(waiting)) == :waiting

      assert [
               {"approve_storage_service", :failed},
               {"revoke_storage_service", :failed}
             ] = Enum.sort(for a <- Administration.audit_trail(), do: {a.operation, a.outcome})
    end

    test "spec-11 §8.4 approval and revocation record who and are audited" do
      admin = an_administrator!()
      waiting = a_waiting_service!(["music"])

      assert {:ok, %{approved_by: by}} =
               Administration.approve_storage_service(admin, waiting.id)

      assert {:error, :already_approved} =
               Administration.approve_storage_service(admin, waiting.id)

      assert {:ok, %{revoked_by: ^by}} =
               Administration.revoke_storage_service(admin, waiting.id)

      assert {:error, :revoked} = Administration.revoke_storage_service(admin, waiting.id)
      assert {:error, :revoked} = Administration.approve_storage_service(admin, waiting.id)
      assert by == admin.id
      assert [_, _, _, _, _] = Administration.audit_trail()
    end

    test "spec-11 §8.5 a revoked service is refused at once, cannot ask again, and gives its work back",
         %{music: music} do
      placed = placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
      key = a_key()
      service = an_approved_service!(["music"], key)
      [work] = claimed!(service)

      {:ok, _revoked} = Administration.revoke_storage_service(an_administrator!(), service.id)

      assert StorageServices.admit(key) == {:error, :revoked}
      assert StorageServices.join(key, said(["music"])) == {:error, :revoked}
      assert StorageServices.report(service, work.lease, read(work)) == {:error, :lease_not_held}
      assert undigested?(placed.id)

      assert [%{asset_id: id}] = claimed!(an_approved_service!(["music"]))
      assert id == placed.id
    end
  end

  describe "what is given" do
    test "spec-11 §8.8 only files of roots it serves that are mounted here",
         %{music: music, films: films} do
      track = placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
      placed!(films, "Another/02.flac", a_large_track(2))
      service = an_approved_service!(["music", "elsewhere"])

      assert [%{asset_id: id, root: "music", path: "An Artist/An Album/01.flac"} = work] =
               claimed!(service)

      assert id == track.id
      assert {work.size, work.mtime} == {track.size, track.mtime}

      File.rm!(Path.join(films.path, Mount.sentinel()))
      assert claimed!(an_approved_service!(["films"])) == []
    end

    test "spec-11 §8.9 a file asked for first, then possible copies, then any other",
         %{music: music, films: films} do
      alone = placed!(music, "A/Alone/01.flac", a_large_track(1, @padding + 1))
      bytes = a_large_track(2, @padding + 2)
      copy = placed!(music, "B/One/02.flac", bytes)
      filed!(films, "B/Two/02.flac", bytes)
      place_all!()
      asked = placed!(music, "C/Asked/01.flac", a_large_track(3, @padding + 3))
      :ok = StorageServices.ask(asked.id)

      assert claimed_ids(["music"]) == [asked.id, copy.id, alone.id]
    end

    test "files of one size with different samples are not possible copies", %{music: music} do
      alone = placed!(music, "A/01.flac", a_large_track(1, @padding + 1))
      second = placed!(music, "A/02.flac", a_large_track(2))
      third = placed!(music, "A/03.flac", a_large_track(3))

      assert second.size == third.size
      assert claimed_ids(["music"]) == [alone.id, second.id, third.id]
    end

    test "spec-11 §8.10 a leased file is given to no other until its lease ends",
         %{music: music} do
      placed = placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
      first = an_approved_service!(["music"])
      second = an_approved_service!(["music"])

      assert [work] = claimed!(first)
      assert claimed!(second) == []
      assert claimed!(first) == []

      assert [work.lease] == StorageServices.extend(first, [work.lease], later(100))
      assert claimed!(second, later(200)) == []
      assert [%{asset_id: id, lease: lease}] = claimed!(second, later(221))
      assert id == placed.id
      refute lease == work.lease

      assert StorageServices.report(first, work.lease, read(work)) == {:error, :lease_not_held}
      assert StorageServices.extend(first, [work.lease, lease]) == []
      assert undigested?(placed.id)
    end

    test "a file not read is given again after a day, or when a service for its root starts",
         %{music: music} do
      placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
      key = a_key()
      service = an_approved_service!(["music"], key)
      [work] = claimed!(service)
      :recorded = StorageServices.report(service, work.lease, :missing)

      assert claimed!(service) == []
      assert [again] = claimed!(service, later(86_401))
      :recorded = StorageServices.report(service, again.lease, :missing)

      {:ok, _waiting} = StorageServices.join(a_key(), said(["music"]))
      assert claimed!(service) == []
      {:ok, service} = StorageServices.join(key, said(["music"]))
      assert [_work] = claimed!(service)
    end
  end

  describe "what is accepted" do
    setup %{music: music} do
      placed = placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
      service = an_approved_service!(["music"])
      [work] = claimed!(service)
      %{placed: placed, service: service, work: work, reading: read(work)}
    end

    test "spec-11 §8.13 a digest and its verification are the System principal's",
         %{placed: placed, service: service, work: work, reading: {:read, read} = reading} do
      assert StorageServices.report(service, work.lease, reading) == :recorded

      digest = read.digest
      assert %Asset{digest: ^digest} = Repo.get!(Asset, placed.id)
      assert [%{outcome: :verified}] = Assets.verifications_of(placed.id)
      refute Repo.exists?(Reading)

      system = Principals.system!().id

      assert [^system] =
               Repo.all(
                 from e in "platform_events",
                   where: e.type == "verified",
                   select: type(e.recorded_by, UUIDv7)
               )
    end

    test "spec-11 §8.11 a lease of another service, and one reported on already, are refused",
         %{placed: placed, service: service, work: work, reading: reading} do
      other = an_approved_service!(["music"])

      assert StorageServices.report(other, work.lease, reading) == {:error, :lease_not_held}

      assert StorageServices.report(service, Ecto.UUID.generate(), reading) ==
               {:error, :lease_not_held}

      assert undigested?(placed.id)

      :recorded = StorageServices.report(service, work.lease, reading)
      assert StorageServices.report(service, work.lease, reading) == {:error, :lease_not_held}
      assert [_once] = Assets.verifications_of(placed.id)
    end

    test "spec-11 §8.12 a reading of another size, time or sample is not recorded",
         %{placed: placed, service: service, work: work, reading: {:read, read}} do
      for {wrong, because, outcome} <- [
            {%{read | size: read.size + 1}, :replaced, :changed},
            {%{read | mtime: read.mtime + 1}, :replaced, :changed},
            {%{read | sample: String.duplicate("0", 64)}, :another_file, :another_file}
          ] do
        Repo.update_all(Reading, set: [lease: work.lease, leased_until: later(60)])

        assert StorageServices.report(service, work.lease, {:read, wrong}) ==
                 {:not_recorded, because}

        assert undigested?(placed.id)
        assert %{outcome: ^outcome} = Repo.get_by!(Reading, asset_id: placed.id)
      end
    end

    test "spec-11 §8.12 a file that has changed here since is not given a digest",
         %{placed: placed, service: service, work: work, reading: reading} do
      File.touch!(path_of(work), placed.mtime + 5)

      assert StorageServices.report(service, work.lease, reading) == {:not_recorded, :replaced}
      assert undigested?(placed.id)
    end

    test "spec-11 §8.12 a file that has gone here since is not given a digest",
         %{placed: placed, service: service, work: work, reading: reading} do
      File.rm!(path_of(work))

      assert StorageServices.report(service, work.lease, reading) == {:not_recorded, :gone}
      assert undigested?(placed.id)
      assert %{count: 1, latest: [%{outcome: :missing}]} = StorageServices.unread(20)
    end

    test "spec-11 §6.3 only a failed disk is recorded as damage",
         %{placed: placed, service: service, work: work} do
      assert StorageServices.report(service, work.lease, {:unreadable, "EACCES"}) == :recorded
      assert undigested?(placed.id)
      assert %{latest: [%{outcome: :unreadable, error: "EACCES"}]} = StorageServices.unread(20)

      [again] = claimed!(service, later(86_401))
      assert StorageServices.report(service, again.lease, {:unreadable, "EIO"}) == :recorded
      assert [%{outcome: :unreadable, reason: reason}] = Assets.verifications_of(placed.id)
      assert is_binary(reason)
      assert placed.id in Enum.map(Assets.findings(), & &1.asset_id)
    end
  end

  test "a file asked for waits for a service where none is connected", %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track(1))
    refute MapSet.member?(StorageServices.unserved([placed.id]), placed.id)

    :ok = StorageServices.ask(placed.id)
    assert MapSet.member?(StorageServices.unserved([placed.id]), placed.id)

    an_approved_service!(["music"])
    refute MapSet.member?(StorageServices.unserved([placed.id]), placed.id)
    assert MapSet.member?(StorageServices.unserved([placed.id], later(181)), placed.id)
  end

  defp claimed_ids(roots, now \\ DateTime.utc_now()),
    do: roots |> an_approved_service!() |> claimed!(now) |> Enum.map(& &1.asset_id)
end
