defmodule Pluteus.Assets do
  @moduledoc "The household's custody of its stored bytes."

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Ecto.Multi
  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Reconstruction
  alias Pluteus.Catalog.Verification
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Jobs.Repo, as: JobsRepo
  alias Pluteus.Lifecycle
  alias Pluteus.PlatformEvents
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias Pluteus.Workers.VerifyAsset

  @doc "Gives an asset a further role."
  @spec add_role(Ecto.UUID.t(), atom(), String.t()) ::
          {:ok, AssetRole.t()} | {:error, Ecto.Changeset.t()}
  def add_role(asset_id, role_class, role) do
    %AssetRole{}
    |> AssetRole.changeset(%{asset_id: asset_id, role_class: role_class, role: role})
    |> Repo.insert()
  end

  @spec roles_of(Ecto.UUID.t()) :: [AssetRole.t()]
  def roles_of(asset_id) do
    Repo.all(from r in AssetRole, where: r.asset_id == ^asset_id, order_by: r.role)
  end

  @spec role_classes_of(Ecto.UUID.t()) :: [atom()]
  def role_classes_of(asset_id) do
    asset_id |> roles_of() |> Enum.map(& &1.role_class) |> Enum.uniq() |> Enum.sort()
  end

  @doc "Adopts an acquired asset as its own normalized master."
  @spec adopt_as_normalized(Ecto.UUID.t(), String.t()) ::
          {:ok, AssetRole.t()} | {:error, Ecto.Changeset.t()}
  def adopt_as_normalized(asset_id, role) do
    add_role(asset_id, :normalized, role)
  end

  @doc "Writes the standardized master produced from a lossless acquisition."
  @spec normalize(Ecto.UUID.t(), map(), String.t() | map()) ::
          {:ok, map()} | {:error, atom(), term(), map()}
  def normalize(asset_id, attrs, name) do
    Multi.new()
    |> Multi.run(:source, fn repo, _changes -> lossless_source(repo, asset_id) end)
    |> Multi.run(:normalized, fn _repo, %{source: source} ->
      Catalog.create_asset(
        source.digital_item_id,
        Map.put(attrs, :essence, :lossless),
        name
      )
      |> case do
        {:ok, %{asset: asset}} -> {:ok, asset}
        {:error, _step, reason, _changes} -> {:error, reason}
      end
    end)
    |> Multi.run(:role, fn _repo, %{normalized: normalized} ->
      add_role(normalized.id, :normalized, attrs[:role] || "standardized-master")
    end)
    |> Repo.transaction()
  end

  @doc "Records one verification attempt, successful or not, with the file error that stopped a read."
  @spec record_verification(Ecto.UUID.t(), atom(), DateTime.t(), String.t() | nil) ::
          {:ok, map()} | {:error, atom(), term(), map()}
  def record_verification(asset_id, outcome, occurred_at \\ DateTime.utc_now(), reason \\ nil) do
    Multi.new()
    |> Multi.insert(
      :verification,
      Verification.changeset(%Verification{}, %{
        asset_id: asset_id,
        outcome: outcome,
        occurred_at: occurred_at,
        reason: reason
      })
    )
    |> Multi.run(:asset, fn repo, _changes ->
      mark_verified(repo, asset_id, outcome, occurred_at)
    end)
    |> Multi.run(:platform_event, fn _repo, %{verification: verification} ->
      announce(verification.outcome, asset_id, occurred_at)
    end)
    |> Repo.transaction()
  end

  defp announce(:verified, asset_id, occurred_at),
    do:
      PlatformEvents.record(
        "verified",
        {:res, asset_id},
        Principals.system!().id,
        occurred_at
      )

  defp announce(outcome, _asset_id, _occurred_at) when outcome in [:mismatched, :unreadable],
    do: {:ok, :not_announced}

  @doc "Compares an asset's bytes with the recorded digest and records the outcome, or asks a storage service to read a library file."
  @spec verify(Ecto.UUID.t(), DateTime.t()) ::
          {:ok, map() | :asked}
          | {:error, atom(), term(), map()}
          | {:not_checked, :replaced | :gone}
  def verify(asset_id, now \\ DateTime.utc_now()) do
    asset = Repo.get!(Asset, asset_id)

    if Storage.library?(asset.location),
      do: verify_in_library(asset, Repo.get!(Acquisition, asset.id), now),
      else: recorded(asset_id, read_against_digest(asset), now)
  end

  defp verify_in_library(asset, recorded, now) do
    case as_recorded(asset.location, recorded) do
      :as_recorded ->
        :ok = StorageServices.ask(asset.id, now)
        {:ok, :asked}

      {:unreadable, _error} = unreadable ->
        recorded(asset.id, unreadable, now)

      {:not_checked, _why} = not_checked ->
        not_checked
    end
  end

  @type reading :: %{
          size: non_neg_integer(),
          mtime: integer(),
          sample: String.t(),
          digest: String.t()
        }

  @doc "Records the digest of a library file read elsewhere, or its comparison with the one recorded."
  @spec record_reading(Ecto.UUID.t(), reading(), DateTime.t()) ::
          {:ok, map()}
          | {:not_checked, :replaced | :gone | :another_file}
          | {:unreadable, File.posix()}
  def record_reading(asset_id, reading, now) do
    asset = Repo.get!(Asset, asset_id)
    recorded = Repo.get!(Acquisition, asset_id)

    with :as_reported <- as_reported(asset, recorded, reading),
         :as_recorded <- as_recorded(asset.location, recorded),
         do: read_elsewhere(asset, recorded, reading.digest, now)
  end

  @doc "Records that the disk could not read a library file still there as recorded."
  @spec record_failed_disk(Ecto.UUID.t(), DateTime.t()) ::
          {:ok, map()} | {:not_checked, :replaced | :gone} | {:unreadable, File.posix()}
  def record_failed_disk(asset_id, now) do
    asset = Repo.get!(Asset, asset_id)

    with :as_recorded <- as_recorded(asset.location, Repo.get!(Acquisition, asset_id)),
         do: recorded(asset_id, {:unreadable, :eio}, now)
  end

  defp as_reported(asset, recorded, reading) do
    cond do
      reading.size != recorded.size or reading.mtime != recorded.mtime ->
        {:not_checked, :replaced}

      is_nil(asset.digest) and reading.sample != recorded.sample ->
        {:not_checked, :another_file}

      true ->
        :as_reported
    end
  end

  defp read_elsewhere(%Asset{digest: nil} = asset, recorded, digest, now),
    do: fingerprinted(asset, recorded, digest, now)

  defp read_elsewhere(%Asset{digest_algorithm: "sha-256"} = asset, _recorded, digest, now) do
    outcome = if digest == String.downcase(asset.digest), do: :verified, else: :mismatched
    recorded(asset.id, outcome, now)
  end

  defp fingerprinted(asset, recorded, digest, now) do
    measured = [digest: digest, digest_algorithm: "sha-256"]

    Actor.as(Principals.system!().id, fn ->
      read = from q in Acquisition, where: q.id == ^recorded.id and q.mtime == ^recorded.mtime

      case Repo.update_all(from(q in read, where: q.size == ^recorded.size), set: measured) do
        {1, _} ->
          {1, _} = Repo.update_all(from(a in Asset, where: a.id == ^asset.id), set: measured)
          recorded(asset.id, :verified, now)

        {0, _} ->
          {:not_checked, :replaced}
      end
    end)
  end

  defp recorded(asset_id, {:unreadable, error}, now) do
    %{"error" => said} = FindingWords.cause(error)
    recorded_as_system(asset_id, :unreadable, now, said)
  end

  defp recorded(asset_id, outcome, now), do: recorded_as_system(asset_id, outcome, now, nil)

  defp recorded_as_system(asset_id, outcome, now, reason) do
    Actor.as(Principals.system!().id, fn ->
      record_verification(asset_id, outcome, now, reason)
    end)
  end

  @doc "Whether the file at a library location is still the one its acquisition records."
  @spec as_recorded(String.t(), Acquisition.t()) ::
          :as_recorded | {:not_checked, :replaced | :gone} | {:unreadable, File.posix()}
  def as_recorded(location, %Acquisition{size: size, mtime: mtime}) do
    case Storage.stat(location) do
      {:ok, %{size: ^size, mtime: ^mtime}} -> :as_recorded
      {:ok, _changed} -> {:not_checked, :replaced}
      {:error, :enoent} -> {:not_checked, :gone}
      {:error, error} -> {:unreadable, error}
    end
  end

  defp read_against_digest(asset) do
    expected = String.downcase(asset.digest)

    case Storage.digest(asset.location, algorithm!(asset.digest_algorithm)) do
      {:ok, ^expected} -> :verified
      {:ok, _other} -> :mismatched
      {:error, error} -> {:unreadable, error}
    end
  end

  defp algorithm!("sha-256"), do: :sha256
  defp algorithm!("sha-512"), do: :sha512

  defp algorithm!(other) do
    raise ArgumentError, "no digest algorithm #{inspect(other)} is supported"
  end

  @doc "Every asset whose most recent check found a mismatch or bytes that could not be read."
  @spec findings() :: [
          %{
            asset_id: Ecto.UUID.t(),
            outcome: :mismatched | :unreadable,
            occurred_at: DateTime.t(),
            reason: String.t() | nil,
            verified_at: DateTime.t() | nil,
            location: String.t(),
            digital_item_id: Ecto.UUID.t()
          }
        ]
  def findings do
    Repo.all(
      from [v, a] in damaged(),
        order_by: [desc: v.occurred_at, asc: v.asset_id],
        select: %{
          asset_id: v.asset_id,
          outcome: v.outcome,
          occurred_at: v.occurred_at,
          reason: v.reason,
          verified_at: a.verified_at,
          location: a.location,
          digital_item_id: a.digital_item_id
        }
    )
  end

  @doc "How many assets' most recent check found a mismatch or bytes that could not be read."
  @spec damaged_count() :: non_neg_integer()
  def damaged_count, do: Repo.aggregate(damaged(), :count)

  defp damaged do
    later =
      from l in Verification,
        where: l.asset_id == parent_as(:found).asset_id,
        where:
          fragment(
            "(?, ?, ?) > (?, ?, ?)",
            l.occurred_at,
            l.inserted_at,
            l.id,
            parent_as(:found).occurred_at,
            parent_as(:found).inserted_at,
            parent_as(:found).id
          )

    from v in Verification,
      as: :found,
      join: a in Asset,
      on: a.id == v.asset_id,
      where: v.outcome != :verified,
      where: not exists(later)
  end

  @doc "How many assets have been checked, and how many had changed or could not be read when last checked."
  @spec checks() :: %{
          checked: non_neg_integer(),
          changed: non_neg_integer(),
          unreadable: non_neg_integer()
        }
  def checks do
    latest =
      from v in Verification,
        join: a in Asset,
        on: a.id == v.asset_id,
        distinct: v.asset_id,
        order_by: [desc: v.occurred_at, desc: v.inserted_at],
        select: %{asset_id: v.asset_id, outcome: v.outcome}

    Repo.one(
      from l in subquery(latest),
        select: %{
          checked: count(l.asset_id),
          changed: filter(count(l.asset_id), l.outcome == :mismatched),
          unreadable: filter(count(l.asset_id), l.outcome == :unreadable)
        }
    )
  end

  @doc "Discards an acquired original in favour of a recompression that reproduces it."
  @spec discard_original(Ecto.UUID.t(), Ecto.UUID.t(), String.t(), Ecto.UUID.t()) ::
          {:ok, Pluteus.Lifecycle.Recycling.t()} | {:error, term()}
  def discard_original(original_id, recompression_id, reconstructed, principal_id) do
    original = Repo.get!(Asset, original_id)
    recompression = Repo.get!(Asset, recompression_id)

    with :ok <- owned(original),
         :ok <- one_holding(original, recompression),
         :ok <- acquired(original),
         algorithm = algorithm!(original.digest_algorithm),
         {:ok, digest} <- reconstruction_digest(reconstructed, algorithm),
         :ok <- reproduces(digest, original) do
      Repo.transaction(fn -> commit_discard(original, recompression, digest, principal_id) end)
    end
  end

  defp commit_discard(original, recompression, digest, principal_id) do
    {:ok, _} =
      %Reconstruction{}
      |> Reconstruction.changeset(%{
        original_id: original.id,
        recompression_id: recompression.id,
        digest: digest,
        digest_algorithm: original.digest_algorithm,
        verified_by: principal_id,
        verified_at: DateTime.utc_now()
      })
      |> Repo.insert()

    {:ok, _} = add_role(recompression.id, :acquired, "reversible-recompression")

    case Lifecycle.recycle(original.id, principal_id) do
      {:ok, recycling} -> recycling
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp owned(%Asset{location: location}) do
    if Storage.library?(location), do: {:error, :original_in_a_library_root}, else: :ok
  end

  defp one_holding(%Asset{digital_item_id: same}, %Asset{digital_item_id: same}), do: :ok
  defp one_holding(_original, _recompression), do: {:error, :not_one_holding}

  defp acquired(%Asset{id: id}) do
    if :acquired in role_classes_of(id), do: :ok, else: {:error, :original_is_not_acquired}
  end

  defp reconstruction_digest(location, algorithm) do
    case Storage.digest(location, algorithm) do
      {:ok, digest} -> {:ok, digest}
      {:error, reason} -> {:error, {:reconstruction_unreadable, reason}}
    end
  end

  defp reproduces(digest, %Asset{digest: expected}) do
    if digest == String.downcase(expected),
      do: :ok,
      else: {:error, :reconstruction_does_not_match}
  end

  @spec verifications_of(Ecto.UUID.t()) :: [Verification.t()]
  def verifications_of(asset_id) do
    Repo.all(from v in Verification, where: v.asset_id == ^asset_id, order_by: v.occurred_at)
  end

  @doc "Every asset the household does not currently know to be intact."
  @spec unverified(DateTime.t()) :: [Asset.t()]
  def unverified(now \\ DateTime.utc_now()), do: Repo.all(unverified_query(now))

  @doc "The same selection as `unverified/1`, unrun, for counting or joining."
  @spec unverified_query(DateTime.t()) :: Ecto.Query.t()
  def unverified_query(now \\ DateTime.utc_now()) do
    from a in Asset,
      as: :unverified,
      where:
        is_nil(a.verified_at) or
          fragment(
            "? + make_interval(secs => ?) < ?",
            a.verified_at,
            a.verification_interval_seconds,
            ^now
          ),
      where: not exists(gone_from_a_library_root())
  end

  defp gone_from_a_library_root do
    from q in Acquisition,
      where: q.id == parent_as(:unverified).id and not is_nil(q.missing_since),
      select: 1
  end

  @doc "Whether library files are read whole again on their root's interval."
  @spec library_corruption_checks?() :: boolean()
  def library_corruption_checks? do
    :pluteus
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:library_corruption_checks)
  end

  @doc "The library assets a schedule asks to have read again: the unverified with a digest, where corruption checks are on."
  @spec library_due_query(DateTime.t()) :: Ecto.Query.t()
  def library_due_query(now \\ DateTime.utc_now()) do
    from a in unverified_query(now),
      where: ^library_corruption_checks?() and like(a.location, "library:%"),
      where: not is_nil(a.digest)
  end

  @doc "Recycles the acquired original of a library file its root no longer holds."
  @spec recycle_gone_original(Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) :: :ok
  def recycle_gone_original(asset_id, principal_id, now) do
    case Lifecycle.state(asset_id) do
      {:live, _res} ->
        {:ok, _recycling} = Lifecycle.recycle(asset_id, principal_id, now: now)
        :ok

      {:recycled, _res, _recycling} ->
        :ok

      {:purged, _res, _tombstone} ->
        :ok
    end
  end

  @doc "The new path of a file a library root's own tools moved or renamed, with its bytes unchanged."
  @spec relocate_in_library(Ecto.UUID.t(), String.t()) :: :ok
  def relocate_in_library(asset_id, location) do
    true = Storage.library?(location)

    {1, _} =
      Repo.update_all(
        from(a in Asset, where: a.id == ^asset_id),
        set: [location: location, updated_at: DateTime.utc_now()]
      )

    :ok
  end

  @doc "The assets a schedule has not checked within their interval, each with its digital item and when it fell due."
  @spec overdue(DateTime.t()) :: [
          %{
            asset_id: Ecto.UUID.t(),
            digital_item_id: Ecto.UUID.t(),
            location: String.t(),
            due: DateTime.t()
          }
        ]
  def overdue(now \\ DateTime.utc_now()) do
    damaged = Enum.map(findings(), & &1.asset_id)

    dated =
      from a in unverified_query(now),
        where: a.id not in ^damaged,
        where: ^library_corruption_checks?() or not like(a.location, "library:%"),
        select: %{
          asset_id: a.id,
          digital_item_id: a.digital_item_id,
          location: a.location,
          due:
            type(
              fragment(
                "(coalesce(?, ?) + make_interval(secs => ?))",
                a.verified_at,
                a.inserted_at,
                a.verification_interval_seconds
              ),
              :utc_datetime_usec
            )
        }

    Repo.all(
      from d in subquery(dated), where: d.due < ^now, order_by: [asc: d.due, asc: d.asset_id]
    )
  end

  @doc "Queues a check of each asset's bytes now."
  @spec check_now([Ecto.UUID.t()]) :: :ok
  def check_now(asset_ids) do
    for asset_id <- asset_ids,
        do: {:ok, _job} = Oban.insert(VerifyAsset.new(%{asset_id: asset_id}))

    :ok
  end

  @doc "The assets among those given whose check is waiting or running."
  @spec checking([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def checking([]), do: MapSet.new()

  def checking(asset_ids) do
    worker = inspect(VerifyAsset)

    queued =
      JobsRepo.all(
        from j in Oban.Job,
          where: j.worker == ^worker,
          where: j.state in ~w(available scheduled executing retryable),
          where: fragment("?->>'asset_id'", j.args) in ^asset_ids,
          select: {fragment("?->>'asset_id'", j.args), j.inserted_at}
      )

    checked =
      Repo.all(
        from v in Verification,
          where: v.asset_id in ^Enum.map(queued, &elem(&1, 0)),
          group_by: v.asset_id,
          select: {v.asset_id, max(v.inserted_at)}
      )
      |> Map.new()

    waiting =
      for {asset, since} <- queued,
          not answered?(checked[asset], since),
          into: MapSet.new(),
          do: asset

    MapSet.union(waiting, StorageServices.asked(asset_ids))
  end

  defp answered?(nil, _since), do: false

  defp answered?(checked, since),
    do: NaiveDateTime.compare(to_naive(checked), to_naive(since)) != :lt

  defp to_naive(%DateTime{} = at), do: DateTime.to_naive(at)
  defp to_naive(%NaiveDateTime{} = at), do: at

  @doc "Subscribes the caller to `{:checked, asset_id}` whenever a check finishes."
  @spec subscribe_checked() :: :ok
  def subscribe_checked, do: Phoenix.PubSub.subscribe(Pluteus.PubSub, "checked")

  @doc "Says that a check of an asset's bytes has finished."
  @spec broadcast_checked(Ecto.UUID.t()) :: :ok
  def broadcast_checked(asset_id),
    do: Phoenix.PubSub.broadcast(Pluteus.PubSub, "checked", {:checked, asset_id})

  @doc "What the household knows about the bytes of a holding held in the given assets."
  @spec standing([Ecto.UUID.t()], DateTime.t()) ::
          %{state: :mismatched | :unreadable | :unverified | :verified, at: DateTime.t() | nil}
          | nil
  def standing(asset_ids, now \\ DateTime.utc_now())
  def standing([], _now), do: nil

  def standing(asset_ids, now) do
    latest =
      Repo.all(
        from v in Verification,
          where: v.asset_id in ^asset_ids,
          distinct: v.asset_id,
          order_by: [asc: v.asset_id, desc: v.occurred_at, desc: v.inserted_at],
          select: v.outcome
      )

    overdue =
      Repo.one(from a in unverified_query(now), where: a.id in ^asset_ids, select: count(a.id))

    cond do
      :mismatched in latest -> %{state: :mismatched, at: nil}
      :unreadable in latest -> %{state: :unreadable, at: nil}
      overdue > 0 -> %{state: :unverified, at: nil}
      true -> %{state: :verified, at: least_recent(asset_ids)}
    end
  end

  defp least_recent(asset_ids) do
    Repo.one(from a in Asset, where: a.id in ^asset_ids, select: min(a.verified_at))
  end

  @doc "The normalized copies an asset supports."
  @spec coupled_to(Ecto.UUID.t()) :: [Ecto.UUID.t()]
  def coupled_to(asset_id) do
    asset = Repo.get!(Asset, asset_id)

    if :acquired in role_classes_of(asset_id) do
      self_supporting =
        from r in AssetRole, where: r.role_class == :acquired, select: r.asset_id

      Repo.all(
        from a in Asset,
          join: r in AssetRole,
          on: r.asset_id == a.id,
          where: a.digital_item_id == ^asset.digital_item_id,
          where: fragment("? IS NOT DISTINCT FROM ?", a.part_sequence, ^asset.part_sequence),
          where: r.role_class == :normalized,
          where: a.id != ^asset_id,
          where: a.id not in subquery(self_supporting),
          select: a.id,
          distinct: true
      )
    else
      []
    end
  end

  defp lossless_source(repo, asset_id) do
    case repo.get(Asset, asset_id) do
      nil ->
        {:error, :no_such_asset}

      %Asset{essence: :lossless} = asset ->
        {:ok, asset}

      %Asset{essence: essence} ->
        {:error, {:only_lossless_essence_is_re_encoded, essence}}
    end
  end

  defp mark_verified(repo, asset_id, :verified, occurred_at) do
    {count, _} =
      repo.update_all(
        from(a in Asset, where: a.id == ^asset_id),
        set: [verified_at: occurred_at, updated_at: DateTime.utc_now()]
      )

    {:ok, count}
  end

  defp mark_verified(_repo, _asset_id, outcome, _occurred_at)
       when outcome in [:mismatched, :unreadable] do
    {:ok, 0}
  end
end
