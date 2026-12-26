defmodule Pluteus.WorkersTest do
  @moduledoc "Scheduled verification of assets, and the recycle-bin purge."

  use Pluteus.DataCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Jobs
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.StorageFixtures
  alias Pluteus.Workers.PurgeExpired
  alias Pluteus.Workers.ScheduleVerification
  alias Pluteus.Workers.VerifyAsset

  setup do
    _system = Principals.system!()
    {:ok, principal} = Principals.create_principal(%{role: "member"})
    %{principal: principal}
  end

  describe "verifying one asset" do
    test "intact bytes are recorded as verified" do
      asset = a_letter_on_disk()

      assert :ok = perform_job(VerifyAsset, %{asset_id: asset.id})

      assert [%{outcome: :verified}] = Assets.verifications_of(asset.id)
      refute asset.id in ids(Assets.unverified())
    end

    test "the check runs with no actor set, as the queue runs it" do
      asset = a_letter_on_disk()
      :ok = Actor.set("")

      assert :ok = perform_job(VerifyAsset, %{asset_id: asset.id})

      assert [%{outcome: :verified}] = Assets.verifications_of(asset.id)
    end

    test "altered bytes are recorded as a mismatch and left as they are" do
      asset = a_letter_on_disk()
      :ok = Storage.put(asset.location, "not the letter")

      assert :ok = perform_job(VerifyAsset, %{asset_id: asset.id})

      assert [%{outcome: :mismatched, reason: nil}] = Assets.verifications_of(asset.id)
      assert Storage.read(asset.location) == "not the letter"
      assert asset.id in ids(Assets.unverified())
    end

    test "missing bytes are recorded as unreadable, with the file error that stopped the read" do
      asset = a_letter_on_disk()
      :ok = Storage.delete(asset.location)

      assert :ok = perform_job(VerifyAsset, %{asset_id: asset.id})

      assert [%{outcome: :unreadable, reason: "no such file or directory"}] =
               Assets.verifications_of(asset.id)
    end

    test "an asset in the recycle bin is still checked", %{principal: principal} do
      asset = a_letter_on_disk()
      {:ok, _} = Lifecycle.recycle(asset.id, principal.id)

      assert :ok = perform_job(VerifyAsset, %{asset_id: asset.id})

      assert [%{outcome: :verified}] = Assets.verifications_of(asset.id)
    end

    test "an asset purged before its turn is cancelled, not failed", %{principal: principal} do
      asset = a_letter_on_disk()
      {:ok, recycling} = Lifecycle.recycle(asset.id, principal.id)
      {:ok, _} = Lifecycle.purge(recycling, DateTime.utc_now())

      assert {:cancel, :purged_before_verification} =
               perform_job(VerifyAsset, %{asset_id: asset.id})
    end

    test "a digest in an algorithm nothing can compute is a defect, and raises" do
      asset = a_letter_on_disk()

      Repo.update_all(from(a in Asset, where: a.id == ^asset.id),
        set: [digest_algorithm: "md4-of-my-own-devising"]
      )

      assert_raise ArgumentError, fn -> Assets.verify(asset.id) end
    end
  end

  describe "scheduling verification" do
    test "every asset not known to be intact gets a job" do
      due = a_letter_on_disk()
      fresh = a_letter_on_disk()
      {:ok, _} = Assets.record_verification(fresh.id, :verified)

      assert :ok = perform_job(ScheduleVerification, %{})

      queued = Enum.map(all_enqueued(worker: VerifyAsset), & &1.args["asset_id"])

      assert due.id in queued
      refute fresh.id in queued
    end

    test "running the schedule twice does not queue an asset twice" do
      asset = a_letter_on_disk()

      :ok = perform_job(ScheduleVerification, %{})
      :ok = perform_job(ScheduleVerification, %{})

      assert [_one] =
               Enum.filter(
                 all_enqueued(worker: VerifyAsset),
                 &(&1.args["asset_id"] == asset.id)
               )
    end

    test "an asset found damaged is not checked again within the hour" do
      asset = a_letter_on_disk()
      now = DateTime.utc_now()
      {:ok, _} = Assets.record_verification(asset.id, :mismatched, DateTime.add(now, -60))

      :ok = perform_job(ScheduleVerification, %{})
      refute asset.id in Enum.map(all_enqueued(worker: VerifyAsset), & &1.args["asset_id"])
    end

    test "an asset found damaged over an hour ago is checked again" do
      asset = a_letter_on_disk()
      now = DateTime.utc_now()
      {:ok, _} = Assets.record_verification(asset.id, :mismatched, DateTime.add(now, -3_700))

      :ok = perform_job(ScheduleVerification, %{})
      assert asset.id in Enum.map(all_enqueued(worker: VerifyAsset), & &1.args["asset_id"])
    end

    test "spec-03 §5.2 the schedule runs on its own, every ten minutes, and the purge daily" do
      crontab = Application.fetch_env!(:pluteus, Oban)[:cron][:crontab]

      assert {"*/10 * * * *", ScheduleVerification} in crontab
      assert {"0 3 * * *", PurgeExpired} in crontab
    end
  end

  describe "spec-01 §14.1. Closing the recycle-bin window" do
    test "a deletion past its window is purged", %{principal: principal} do
      {:ok, %{work: work}} = Catalog.create_work("The Dig")
      long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)
      {:ok, _} = Lifecycle.recycle(work.id, principal.id, now: long_ago)

      assert :ok = perform_job(PurgeExpired, %{})

      assert {:purged, _res, _tombstone} = Lifecycle.state(work.id)
    end

    test "bytes it could not remove are the job's error", %{principal: principal} do
      asset = a_letter_on_disk()
      :ok = Storage.delete(asset.location)
      long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)
      {:ok, _} = Lifecycle.recycle(asset.id, principal.id, now: long_ago)

      assert {:error, {:bytes_not_removed, [{location, :enoent}]}} =
               perform_job(PurgeExpired, %{})

      assert location == asset.location
      assert {:purged, _res, _tombstone} = Lifecycle.state(asset.id)
    end

    test "bytes it could not remove are a finding that outlives the job", %{principal: principal} do
      asset = a_letter_on_disk()
      :ok = Storage.delete(asset.location)
      long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)
      {:ok, _} = Lifecycle.recycle(asset.id, principal.id, now: long_ago)

      {:error, _} = perform_job(PurgeExpired, %{})
      Jobs.Repo.delete_all("oban_jobs")

      assert [%{stage: :purge, kind: "bytes_not_removed", location: location, detail: detail}] =
               Pluteus.Ingest.open_findings()

      assert location == asset.location
      assert detail == %{"error" => "no such file or directory"}
    end
  end

  defp ids(assets), do: Enum.map(assets, & &1.id)

  defp a_letter_on_disk do
    {:ok, %{manifestation: manifestation}} =
      Catalog.create_work("Letter from Ada, 12 April 1943")

    {:ok, %{digital_item: digital_item}} =
      Catalog.create_digital_item(manifestation.id, "Letter from Ada, 12 April 1943")

    location = StorageFixtures.stored!("1943-04-12.tiff", StorageFixtures.png("letter"))

    attrs = %{
      location: location,
      essence: :lossless,
      verification_interval_seconds: 90 * 86_400,
      roles: [%{role_class: :acquired, role: "original-scan"}]
    }

    {:ok, %{asset: asset}} = Catalog.create_asset(digital_item.id, attrs, "1943-04-12.tiff")
    asset
  end
end
