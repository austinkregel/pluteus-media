defmodule Pluteus.StorageServices do
  @moduledoc "The services that read library files whole beside the disks, and what each is given, sends and reports."

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Pluteus.Assets
  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Library
  alias Pluteus.Operations
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.StorageServices.Arrivals
  alias Pluteus.StorageServices.Due
  alias Pluteus.StorageServices.Reading
  alias Pluteus.StorageServices.Service
  alias Pluteus.StorageServices.Sound

  @most_waiting 5
  @forgotten_after_seconds 3_600
  @connected_within_seconds 180
  @lease_seconds 120
  @files_at_once 16
  @container_bytes 16 * 1024 * 1024
  @per_statement 5_000

  @type said :: %{
          optional(:name | :version | :roots | :stopped_at | :stopped_because) => term()
        }

  @type work :: %{
          asset_id: Ecto.UUID.t(),
          kind: Reading.kind(),
          lease: Ecto.UUID.t(),
          root: String.t(),
          path: String.t(),
          size: non_neg_integer(),
          mtime: integer(),
          send: String.t() | nil
        }

  @type sent :: %{size: non_neg_integer(), mtime: integer(), sent: non_neg_integer()}

  @type report ::
          {:read, Assets.reading()}
          | {:sent, sent()}
          | :changed
          | :missing
          | {:unreadable, String.t()}
          | {:unsendable, String.t()}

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
          files = mounted |> Enum.filter(&(&1 in served)) |> next(now)
          lease(files, service, now)
          {:ok, files}
        end
      end)

    :ok = Operations.announce_change()
    given
  end

  defp next(roots, now) do
    case Repo.all(from q in Due.digests(roots, now), limit: @files_at_once) do
      [] -> if room_for_sound?(), do: roots |> Due.sound(now) |> first_sound(), else: []
      files -> Enum.map(files, &work(&1, :digest, nil))
    end
  end

  defp first_sound(due) do
    for file <- Repo.all(from q in due, limit: 1), do: work(file, :audio, Sound.sent_in(file))
  end

  defp room_for_sound? do
    arrived = from r in Reading, select: type(coalesce(sum(r.sent), 0), :integer)
    Repo.one(arrived) < config(:arrivals_bytes)
  end

  defp work(%Acquisition{} = file, kind, sent_in) do
    %{
      asset_id: file.id,
      kind: kind,
      lease: Ecto.UUID.generate(),
      root: file.root,
      path: file.inbox_path,
      size: file.size,
      mtime: file.mtime,
      send: sent_in
    }
  end

  defp lease(files, service, now) do
    rows =
      for file <- files do
        %{
          asset_id: file.asset_id,
          kind: file.kind,
          service_id: service.id,
          lease: file.lease,
          leased_until: DateTime.add(now, @lease_seconds),
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(Reading, rows,
      conflict_target: [:asset_id, :kind],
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

  @doc "Keeps one part of the sound a service sends under a lease it holds."
  @spec take_part(Service.t(), Ecto.UUID.t(), non_neg_integer(), binary()) ::
          :ok | {:error, :lease_not_held | :too_long | :out_of_place}
  def take_part(%Service{id: id}, lease, offset, bytes) do
    held =
      from r in Reading,
        join: q in Acquisition,
        on: q.id == r.asset_id,
        where: r.service_id == ^id and r.lease == ^lease and r.kind == :audio,
        select: q.size

    case Repo.one(held) do
      nil ->
        {:error, :lease_not_held}

      size when offset + byte_size(bytes) > size + @container_bytes ->
        {:error, :too_long}

      _size ->
        Arrivals.write(lease, offset, bytes)
    end
  end

  @doc "Records what a service found of a file it holds the lease of."
  @spec report(Service.t(), Ecto.UUID.t(), report(), DateTime.t()) ::
          :recorded | {:not_recorded, atom()} | {:error, :lease_not_held | :another_kind}
  def report(%Service{} = service, lease, report, now \\ DateTime.utc_now()) do
    with {:ok, {asset_id, kind} = reading} <- take_back(service, lease, kinds_of(report)) do
      outcome = conclude(reading, lease, report, now)
      if kind == :audio, do: Arrivals.discard(lease), else: Assets.broadcast_checked(asset_id)
      :ok = Operations.announce_change()
      outcome
    end
  end

  defp kinds_of({:read, _reading}), do: [:digest]
  defp kinds_of({sound, _said}) when sound in [:sent, :unsendable], do: [:audio]
  defp kinds_of(_not_read), do: [:digest, :audio]

  defp take_back(%Service{id: id}, lease, kinds) do
    held = from r in Reading, where: r.service_id == ^id and r.lease == ^lease

    taken =
      from r in held, where: r.kind in ^kinds, select: {r.asset_id, r.kind}

    case Repo.update_all(taken, set: [lease: nil, leased_until: nil]) do
      {1, [reading]} -> {:ok, reading}
      {0, []} -> {:error, if(Repo.exists?(held), do: :another_kind, else: :lease_not_held)}
    end
  end

  defp conclude({asset_id, :digest} = reading, _lease, {:read, read}, now) do
    case Assets.record_reading(asset_id, read, now) do
      {:ok, _changes} ->
        Repo.delete_all(row(reading))
        :recorded

      refused ->
        not_recorded(reading, refused, now)
    end
  end

  defp conclude({asset_id, :audio} = reading, lease, {:sent, said}, now) do
    asset = Repo.get!(Asset, asset_id)
    recorded = Repo.get!(Acquisition, asset_id)

    with :as_recorded <- as_said(recorded, said),
         :as_recorded <- Assets.as_recorded(asset.location, recorded),
         :its_sound <- arrived(lease, said, recorded) do
      :ok = Arrivals.keep(lease, asset_id)

      {1, _} =
        Repo.update_all(row(reading), set: [arrived_at: now, sent: said.sent, updated_at: now])

      :recorded
    else
      refused -> not_recorded(reading, refused, now)
    end
  end

  defp conclude({asset_id, _kind} = reading, _lease, {:unreadable, "EIO" = error}, now) do
    case Assets.record_failed_disk(asset_id, now) do
      {:ok, _changes} -> not_read(reading, :unreadable, error, now)
      refused -> not_recorded(reading, refused, now)
    end
  end

  defp conclude(reading, _lease, {outcome, error}, now)
       when outcome in [:unreadable, :unsendable],
       do: not_read(reading, outcome, error, now)

  defp conclude(reading, _lease, outcome, now) when outcome in [:changed, :missing],
    do: not_read(reading, outcome, nil, now)

  defp as_said(%Acquisition{size: size, mtime: mtime}, %{size: size, mtime: mtime}),
    do: :as_recorded

  defp as_said(_recorded, _said), do: {:not_checked, :replaced}

  defp arrived(lease, %{sent: sent}, recorded) do
    location = Arrivals.arriving(lease)

    if match?({:ok, %{size: ^sent}}, Storage.stat(location)) and Sound.of?(location, recorded),
      do: :its_sound,
      else: {:not_checked, :another_sound}
  end

  defp not_recorded(reading, {:not_checked, why}, now) do
    :recorded = not_read(reading, outcome_of(why), nil, now)
    {:not_recorded, why}
  end

  defp not_recorded(reading, {:unreadable, error}, now) do
    :recorded = not_read(reading, :unreadable, error |> to_string() |> String.upcase(), now)
    {:not_recorded, :unreadable}
  end

  defp outcome_of(:replaced), do: :changed
  defp outcome_of(:gone), do: :missing
  defp outcome_of(why) when why in [:another_file, :another_sound], do: why

  defp not_read(reading, outcome, error, now) do
    {1, _} =
      Repo.update_all(row(reading),
        set: [outcome: outcome, error: error, finished_at: now, asked_at: nil, updated_at: now]
      )

    :recorded
  end

  defp row({asset_id, kind}),
    do: from(r in Reading, where: r.asset_id == ^asset_id and r.kind == ^kind)

  @doc "Where the sound of an asset is, or nil where it has not arrived."
  @spec sound(Ecto.UUID.t()) :: String.t() | nil
  def sound(asset_id) do
    arrived = from r in row({asset_id, :audio}), where: not is_nil(r.arrived_at)
    if Repo.exists?(arrived), do: Arrivals.location(asset_id)
  end

  @doc "The assets among those given whose sound has arrived."
  @spec arrived([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def arrived(asset_ids) do
    MapSet.new(
      Repo.all(
        from r in Reading,
          where: r.asset_id in ^asset_ids and not is_nil(r.arrived_at),
          select: r.asset_id
      )
    )
  end

  @doc "Wants the sound of these assets and of no other, and removes what arrived of any other."
  @spec want_only([Ecto.UUID.t()], DateTime.t()) :: :ok
  def want_only(asset_ids, now \\ DateTime.utc_now()) do
    wanted = MapSet.new(asset_ids)

    one_at_a_time(fn ->
      known = MapSet.new(Repo.all(from r in Reading, where: r.kind == :audio, select: r.asset_id))
      forget(MapSet.difference(known, wanted), now)
      want(MapSet.difference(wanted, known), now)
    end)

    sweep(now)
  end

  defp forget(asset_ids, now) do
    for some <- Enum.chunk_every(asset_ids, @per_statement) do
      {_count, forgotten} =
        Repo.delete_all(
          from r in Reading,
            where: r.kind == :audio and r.asset_id in ^some,
            where: is_nil(r.leased_until) or r.leased_until <= ^now,
            select: r.asset_id
        )

      Enum.each(forgotten, &Arrivals.drop/1)
    end
  end

  defp want(asset_ids, now) do
    for some <- Enum.chunk_every(asset_ids, @per_statement) do
      rows = Enum.map(some, &%{asset_id: &1, kind: :audio, inserted_at: now, updated_at: now})
      Repo.insert_all(Reading, rows)
    end
  end

  defp sweep(now) do
    held =
      Repo.all(
        from r in Reading,
          where: r.kind == :audio and (not is_nil(r.arrived_at) or not is_nil(r.lease)),
          select: {r.asset_id, r.lease}
      )

    held
    |> Enum.map(fn
      {asset_id, nil} -> Arrivals.location(asset_id)
      {_asset_id, lease} -> Arrivals.arriving(lease)
    end)
    |> Arrivals.sweep(now)
  end

  @doc "Asks for a library file to be read whole, before any that is not asked for."
  @spec ask(Ecto.UUID.t(), DateTime.t()) :: :ok
  def ask(asset_id, now \\ DateTime.utc_now()) do
    {1, _} =
      Repo.insert_all(
        Reading,
        [%{asset_id: asset_id, kind: :digest, asked_at: now, inserted_at: now, updated_at: now}],
        conflict_target: [:asset_id, :kind],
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

  @doc "How many files could not be read or their sound sent, and the latest of them, each with why it last was not."
  @spec unread(pos_integer()) :: %{count: non_neg_integer(), latest: [map()]}
  def unread(limit) do
    last_of_each =
      from r in Reading,
        where: not is_nil(r.outcome),
        distinct: r.asset_id,
        order_by: [asc: r.asset_id, desc: r.finished_at, asc: r.kind]

    %{
      count: Repo.aggregate(last_of_each, :count),
      latest:
        Repo.all(
          from r in subquery(last_of_each),
            join: a in Asset,
            on: a.id == r.asset_id,
            order_by: [desc: r.finished_at, asc: r.asset_id],
            limit: ^limit,
            select: %{
              asset_id: r.asset_id,
              kind: r.kind,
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

  defp config(key), do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)

  defp one_at_a_time(work) do
    {:ok, result} =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext('storage_services'))")
        work.()
      end)

    result
  end
end
