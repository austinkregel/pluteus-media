defmodule Pluteus.StorageServices do
  @moduledoc "The services that read library files whole beside the disks, and what each is given and reports."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Catalog.Asset
  alias Pluteus.Library
  alias Pluteus.Operations
  alias Pluteus.Repo
  alias Pluteus.StorageServices.Due
  alias Pluteus.StorageServices.Reading
  alias Pluteus.StorageServices.Service

  @most_waiting 5
  @forgotten_after_seconds 3_600
  @connected_within_seconds 180
  @lease_seconds 120
  @files_at_once 16

  @type said :: %{optional(:name | :version | :roots) => term()}

  @type work :: %{
          lease: Ecto.UUID.t(),
          root: String.t(),
          path: String.t(),
          size: non_neg_integer(),
          mtime: integer()
        }

  @type report ::
          {:read, Assets.reading()} | :changed | :missing | {:unreadable, String.t()}

  @doc "How long a lease lasts, in seconds."
  @spec lease_seconds() :: pos_integer()
  def lease_seconds, do: @lease_seconds

  @doc "The service a key belongs to, recorded as a request to join where the key is new."
  @spec join(String.t(), said(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, :revoked | :too_many_waiting | Ecto.Changeset.t()}
  def join(key, said, now \\ DateTime.utc_now()) do
    joined =
      one_at_a_time(fn ->
        case Repo.get_by(Service, key_digest: digest(key)) do
          nil -> request(key, said, now)
          %Service{revoked_at: nil} = service -> returned(service, said, now)
          %Service{} = service -> still_asking(service, now)
        end
      end)

    :ok = Operations.announce_change()
    joined
  end

  defp request(key, said, now) do
    Repo.delete_all(
      from s in waiting(), where: s.last_seen_at < ^DateTime.add(now, -@forgotten_after_seconds)
    )

    if Repo.aggregate(waiting(), :count) >= @most_waiting do
      {:error, :too_many_waiting}
    else
      %Service{key_digest: digest(key), code: code(key), roots: []}
      |> Service.said_changeset(said, now)
      |> Repo.insert()
    end
  end

  defp returned(service, said, now) do
    with {:ok, service} <- service |> Service.said_changeset(said, now) |> Repo.update() do
      if standing(service) == :approved, do: give_again(service.roots)
      {:ok, service}
    end
  end

  defp give_again(roots) do
    Repo.delete_all(
      from r in Reading,
        join: a in Asset,
        on: a.id == r.asset_id,
        where: not is_nil(r.outcome) and is_nil(r.asked_at) and is_nil(r.lease),
        where: fragment("split_part(?, ':', 2)", a.location) in ^roots
    )
  end

  defp still_asking(service, now) do
    seen(service.id, now)
    {:error, :revoked}
  end

  @doc "The approved service a key belongs to."
  @spec admit(String.t(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, :unknown | :waiting | :revoked}
  def admit(key, now \\ DateTime.utc_now()) do
    case Repo.get_by(Service, key_digest: digest(key)) do
      nil ->
        {:error, :unknown}

      service ->
        seen(service.id, now)

        cond do
          service.revoked_at -> {:error, :revoked}
          service.approved_at -> {:ok, service}
          true -> {:error, :waiting}
        end
    end
  end

  @doc "Gives a service files to read, of the roots it serves that are mounted here."
  @spec claim(Service.t(), [String.t()], DateTime.t()) ::
          {:ok, [work()]} | {:error, Ecto.Changeset.t()}
  def claim(%Service{} = service, roots, now \\ DateTime.utc_now()) do
    mounted = Library.roots() |> Enum.filter(&Library.mounted?/1) |> Enum.map(& &1.name)

    given =
      one_at_a_time(fn ->
        said = %{roots: roots}

        with {:ok, %Service{roots: served}} <-
               service |> Service.said_changeset(said, now) |> Repo.update() do
          files =
            mounted
            |> Enum.filter(&(&1 in served))
            |> Due.query(now)
            |> then(&from(f in &1, limit: @files_at_once))
            |> Repo.all()
            |> Enum.map(&Map.put(&1, :lease, Ecto.UUID.generate()))

          lease(files, service, now)
          {:ok, files}
        end
      end)

    :ok = Operations.announce_change()
    given
  end

  defp lease(files, service, now) do
    rows =
      for file <- files do
        %{
          asset_id: file.asset_id,
          service_id: service.id,
          lease: file.lease,
          leased_until: DateTime.add(now, @lease_seconds),
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(Reading, rows,
      conflict_target: :asset_id,
      on_conflict:
        {:replace,
         [:service_id, :lease, :leased_until, :outcome, :error, :finished_at, :updated_at]}
    )
  end

  @doc "Extends the leases a service still holds among those named, and names them."
  @spec extend(Service.t(), [Ecto.UUID.t()], DateTime.t()) :: [Ecto.UUID.t()]
  def extend(%Service{id: id}, leases, now \\ DateTime.utc_now()) do
    {_count, held} =
      Repo.update_all(
        from(r in Reading,
          where: r.service_id == ^id and r.lease in ^leases,
          select: r.lease
        ),
        set: [leased_until: DateTime.add(now, @lease_seconds), updated_at: now]
      )

    held
  end

  @doc "Records what a service found of a file it holds the lease of."
  @spec report(Service.t(), Ecto.UUID.t(), report(), DateTime.t()) ::
          :recorded | {:not_recorded, atom()} | {:error, :lease_not_held}
  def report(%Service{} = service, lease, report, now \\ DateTime.utc_now()) do
    with {:ok, asset_id} <- take_back(service, lease) do
      outcome = conclude(asset_id, report, now)
      :ok = Assets.broadcast_checked(asset_id)
      :ok = Operations.announce_change()
      outcome
    end
  end

  defp take_back(%Service{id: id}, lease) do
    held = from r in Reading, where: r.service_id == ^id and r.lease == ^lease, select: r.asset_id

    case Repo.update_all(held, set: [lease: nil, leased_until: nil]) do
      {1, [asset_id]} -> {:ok, asset_id}
      {0, []} -> {:error, :lease_not_held}
    end
  end

  defp conclude(asset_id, {:read, reading}, now) do
    case Assets.record_reading(asset_id, reading, now) do
      {:ok, _changes} ->
        Repo.delete_all(from r in Reading, where: r.asset_id == ^asset_id)
        :recorded

      refused ->
        not_recorded(asset_id, refused, now)
    end
  end

  defp conclude(asset_id, {:unreadable, "EIO" = error}, now) do
    case Assets.record_failed_disk(asset_id, now) do
      {:ok, _changes} -> not_read(asset_id, :unreadable, error, now)
      refused -> not_recorded(asset_id, refused, now)
    end
  end

  defp conclude(asset_id, {:unreadable, error}, now),
    do: not_read(asset_id, :unreadable, error, now)

  defp conclude(asset_id, outcome, now) when outcome in [:changed, :missing],
    do: not_read(asset_id, outcome, nil, now)

  defp not_recorded(asset_id, {:not_checked, why}, now) do
    :recorded = not_read(asset_id, outcome_of(why), nil, now)
    {:not_recorded, why}
  end

  defp not_recorded(asset_id, {:unreadable, error}, now) do
    :recorded = not_read(asset_id, :unreadable, error |> to_string() |> String.upcase(), now)
    {:not_recorded, :unreadable}
  end

  defp outcome_of(:replaced), do: :changed
  defp outcome_of(:gone), do: :missing
  defp outcome_of(:another_file), do: :another_file

  defp not_read(asset_id, outcome, error, now) do
    {1, _} =
      Repo.update_all(from(r in Reading, where: r.asset_id == ^asset_id),
        set: [outcome: outcome, error: error, finished_at: now, asked_at: nil, updated_at: now]
      )

    :recorded
  end

  @doc "Asks for a library file to be read whole, before any that is not asked for."
  @spec ask(Ecto.UUID.t(), DateTime.t()) :: :ok
  def ask(asset_id, now \\ DateTime.utc_now()) do
    {1, _} =
      Repo.insert_all(
        Reading,
        [%{asset_id: asset_id, asked_at: now, inserted_at: now, updated_at: now}],
        conflict_target: :asset_id,
        on_conflict: from(r in Reading, update: [set: [asked_at: coalesce(r.asked_at, ^now)]])
      )

    :ok
  end

  @doc "Every asset asked for and not yet read."
  @spec asked() :: [Ecto.UUID.t()]
  def asked,
    do: Repo.all(from r in Reading, where: not is_nil(r.asked_at), select: r.asset_id)

  @doc "The assets among those given that have been asked for and not yet read."
  @spec asked([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def asked(asset_ids) do
    MapSet.new(
      Repo.all(
        from r in Reading,
          where: r.asset_id in ^asset_ids and not is_nil(r.asked_at),
          select: r.asset_id
      )
    )
  end

  @doc "The assets among those given that have been asked for and no connected service serves."
  @spec unserved([Ecto.UUID.t()], DateTime.t()) :: MapSet.t(Ecto.UUID.t())
  def unserved(asset_ids, now \\ DateTime.utc_now()) do
    served =
      for %Service{} = service <- approved(), connected?(service, now), do: service.roots

    MapSet.new(
      Repo.all(
        from r in Reading,
          join: a in Asset,
          on: a.id == r.asset_id,
          where: r.asset_id in ^asset_ids and not is_nil(r.asked_at),
          where: fragment("split_part(?, ':', 2)", a.location) not in ^List.flatten(served),
          select: r.asset_id
      )
    )
  end

  @doc "Whether a service was heard from lately."
  @spec connected?(Service.t(), DateTime.t()) :: boolean()
  def connected?(%Service{last_seen_at: seen}, now \\ DateTime.utc_now()),
    do: DateTime.diff(now, seen) < @connected_within_seconds

  @doc "The services that wait, are approved, or were revoked and still ask, each with how many files it is reading."
  @spec list(DateTime.t()) :: [%{service: Service.t(), standing: atom(), reading: integer()}]
  def list(now \\ DateTime.utc_now()) do
    heard_since = DateTime.add(now, -@forgotten_after_seconds)

    reading =
      Map.new(
        Repo.all(
          from r in Reading,
            where: r.leased_until > ^now,
            group_by: r.service_id,
            select: {r.service_id, count()}
        )
      )

    services =
      Repo.all(
        from s in Service,
          where:
            (not is_nil(s.approved_at) and is_nil(s.revoked_at)) or
              (s.last_seen_at >= ^heard_since and
                 (is_nil(s.revoked_at) or s.last_seen_at > s.revoked_at)),
          order_by: s.id
      )

    for service <- services do
      %{service: service, standing: standing(service), reading: Map.get(reading, service.id, 0)}
    end
  end

  @doc "Whether a service waits, is approved or is revoked."
  @spec standing(Service.t()) :: :waiting | :approved | :revoked
  def standing(%Service{revoked_at: %DateTime{}}), do: :revoked
  def standing(%Service{approved_at: %DateTime{}}), do: :approved
  def standing(%Service{}), do: :waiting

  @doc "How many files could not be read, and the latest of them, each with why."
  @spec unread(pos_integer()) :: %{count: non_neg_integer(), latest: [map()]}
  def unread(limit) do
    unread =
      from r in Reading,
        join: a in Asset,
        on: a.id == r.asset_id,
        where: not is_nil(r.outcome)

    %{
      count: Repo.aggregate(unread, :count),
      latest:
        Repo.all(
          from [r, a] in unread,
            order_by: [desc: r.finished_at, asc: r.asset_id],
            limit: ^limit,
            select: %{
              asset_id: r.asset_id,
              location: a.location,
              outcome: r.outcome,
              error: r.error
            }
        )
    }
  end

  @doc "Approves a service that waits."
  @spec approve(Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, :no_such_service | :revoked | :already_approved}
  def approve(id, principal_id, now \\ DateTime.utc_now()) do
    decided(id, fn service ->
      case standing(service) do
        :waiting -> service |> Service.approval_changeset(principal_id, now) |> Repo.update()
        :approved -> {:error, :already_approved}
        :revoked -> {:error, :revoked}
      end
    end)
  end

  @doc "Revokes a service, or refuses one that waits, and takes back what it was given."
  @spec revoke(Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Service.t()} | {:error, :no_such_service | :revoked}
  def revoke(id, principal_id, now \\ DateTime.utc_now()) do
    decided(id, fn service ->
      if standing(service) == :revoked do
        {:error, :revoked}
      else
        Repo.update_all(from(r in Reading, where: r.service_id == ^id and not is_nil(r.lease)),
          set: [lease: nil, leased_until: nil]
        )

        service |> Service.revocation_changeset(principal_id, now) |> Repo.update()
      end
    end)
  end

  defp decided(id, decide) do
    decided =
      one_at_a_time(fn ->
        case Repo.get(Service, id) do
          nil -> {:error, :no_such_service}
          service -> decide.(service)
        end
      end)

    :ok = Operations.announce_change()
    decided
  end

  @doc "The code a person compares to know which service a request is."
  @spec code(String.t()) :: String.t()
  def code(key) do
    <<first::binary-size(4), second::binary-size(4), _rest::binary>> =
      Base.encode32(:crypto.hash(:sha256, "code:" <> key))

    first <> "-" <> second
  end

  defp digest(key), do: :sha256 |> :crypto.hash(key) |> Base.encode16(case: :lower)

  defp seen(id, now),
    do: {1, _} = Repo.update_all(from(s in Service, where: s.id == ^id), set: [last_seen_at: now])

  defp waiting,
    do: from(s in Service, where: is_nil(s.approved_at) and is_nil(s.revoked_at))

  defp approved,
    do: Repo.all(from s in Service, where: not is_nil(s.approved_at) and is_nil(s.revoked_at))

  defp one_at_a_time(work) do
    {:ok, result} =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext('storage_services'))")
        work.()
      end)

    result
  end
end
