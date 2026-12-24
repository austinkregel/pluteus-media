defmodule Pluteus.Rebuild do
  @moduledoc "Clears what placement derived and places every acquisition again under the current rules."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Changes
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Jobs
  alias Pluteus.Library.Adopt
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage

  @phases [
    [:duplicate_candidates, :match_records],
    [:presentation_assets, :verifications, :sound_vectors, :sound_indexes, :reconstructions],
    [:ingest_findings, :platform_events],
    [
      :events,
      :resume_positions,
      :now_playing,
      :play_queue_entries,
      :play_queues,
      :ratings,
      :stars,
      :continue_dismissals,
      :principal_expression_choices,
      :playlist_entries
    ],
    [
      :analysis_sources,
      :extents,
      :categories,
      :credits,
      :work_creators,
      :work_inspirations,
      :work_parts,
      :aggregations,
      :embodiments,
      :manifestation_parts,
      :associations,
      :artist_keys,
      :issuer_keys,
      :narration_keys,
      :place_keys,
      :release_keys,
      :serial_keys,
      :time_span_keys,
      :musicbrainz_artists
    ],
    [:annotations, :addresses, :derivations],
    [:acquisitions],
    [:assets, :digital_items, :items, :manifestations, :expressions, :works],
    [:recycled_res, :recyclings, :tombstones],
    [:nomens, :res]
  ]

  @unfinished_jobs ~w(available scheduled retryable executing)

  @type plan :: %{
          tables: [{atom(), non_neg_integer()}],
          reset: %{library: non_neg_integer(), inbox: non_neg_integer()},
          purged: non_neg_integer(),
          recycled: non_neg_integer(),
          files: [String.t()],
          stars: [map()],
          decisions: [map()],
          jobs: non_neg_integer()
        }

  @doc "The tables cleared in order, phase by phase."
  @spec phases() :: [[atom()]]
  def phases, do: @phases

  @doc "What a rebuild would remove, reset, carry across and cancel."
  @spec plan() :: plan()
  def plan do
    %{
      tables: for(table <- List.flatten(@phases), do: {table, count(table)}),
      reset: %{
        library: Repo.aggregate(kept_acquisitions(false), :count),
        inbox: Repo.aggregate(kept_acquisitions(true), :count)
      },
      purged: Repo.aggregate(dead(:tombstones), :count),
      recycled: Repo.aggregate(dead(:recycled_res), :count),
      files: files(),
      stars: stars(),
      decisions: decisions(),
      jobs: Jobs.Repo.aggregate(unfinished_jobs(), :count)
    }
  end

  @doc "Cancels unfinished jobs, clears the derived catalogue and deletes its files, returning the plan it acted on."
  @spec clear!() :: plan()
  def clear! do
    plan = plan()

    {_count, _} =
      Jobs.Repo.update_all(unfinished_jobs(),
        set: [state: "cancelled", cancelled_at: DateTime.utc_now()]
      )

    system = Principals.system!().id

    Enum.each(@phases, &clear_phase(&1, system))
    Enum.each(files(), &(:ok = Storage.delete(&1)))
    plan
  end

  defp clear_phase(phase, system) do
    {:ok, :ok} =
      Repo.transaction(
        fn ->
          Actor.set(system)
          Changes.unrecorded(fn -> Enum.each(phase, &clear_table/1) end)
        end,
        timeout: :infinity
      )

    Enum.each(phase, &Repo.query!("ANALYZE #{&1}", [], timeout: :infinity))
  end

  @doc "Runs adoption, identification and placement until a round changes no acquisition's state."
  @spec place_all!() :: %{atom() => non_neg_integer()}
  def place_all! do
    before = states()
    Adopt.pass()
    Ingest.identify_due(Ingest.inbox())
    Place.place_due(Ingest.inbox())
    after_round = states()

    if after_round == before, do: after_round, else: place_all!()
  end

  @doc "Stars each artist a star was carried for again, returning those whose artist did not return."
  @spec restar!([map()]) :: [map()]
  def restar!(stars) do
    {found, missing} =
      stars
      |> Enum.map(&{&1, artist_for(&1.keys)})
      |> Enum.split_with(fn {_star, artist} -> artist != nil end)

    now = DateTime.utc_now()

    Repo.insert_all(
      "stars",
      for {star, artist} <- found do
        %{
          principal_id: Ecto.UUID.dump!(star.principal_id),
          res_id: Ecto.UUID.dump!(artist),
          starred_at: star.starred_at,
          inserted_at: now,
          updated_at: now
        }
      end
    )

    Enum.map(missing, &elem(&1, 0))
  end

  defp clear_table(:platform_events) do
    Repo.delete_all(
      from(e in "platform_events",
        where:
          not is_nil(e.res_id) or
            e.acquisition_id in subquery(from(a in dead(), select: a.id))
      ),
      timeout: :infinity
    )
  end

  defp clear_table(:acquisitions) do
    Repo.delete_all(dead(), timeout: :infinity)

    Repo.update_all(
      Acquisition,
      [
        set: [
          state: :stored,
          digital_item_id: nil,
          category: nil,
          format: nil,
          probe: nil,
          streams: nil,
          essence: nil,
          media_class: nil,
          companion_kind: nil,
          container_tags: %{},
          decoded_ms: nil,
          updated_at: DateTime.utc_now()
        ]
      ],
      timeout: :infinity
    )
  end

  defp clear_table(table) when table in [:nomens, :res] do
    Repo.delete_all(not_kept(table), timeout: :infinity)
  end

  defp clear_table(table) do
    Repo.delete_all(to_string(table), timeout: :infinity)
  end

  defp count(:platform_events) do
    Repo.aggregate(
      from(e in "platform_events",
        where:
          not is_nil(e.res_id) or
            e.acquisition_id in subquery(from(a in dead(), select: a.id))
      ),
      :count,
      timeout: :infinity
    )
  end

  defp count(:acquisitions), do: Repo.aggregate(dead(), :count, timeout: :infinity)

  defp count(table) when table in [:nomens, :res],
    do: Repo.aggregate(not_kept(table), :count, timeout: :infinity)

  defp count(table), do: Repo.aggregate(to_string(table), :count, timeout: :infinity)

  defp not_kept(table) do
    kept = kept_res()
    from(r in to_string(table), where: r.id not in type(^kept, {:array, Ecto.UUID}))
  end

  defp kept_res do
    agents = Repo.all(from(s in "source_agents", select: type(s.agent_id, Ecto.UUID)))

    names =
      Repo.all(
        from(n in "nomens",
          where: n.res_id in type(^agents, {:array, Ecto.UUID}),
          select: type(n.id, Ecto.UUID)
        )
      )

    agents ++ names
  end

  defp dead do
    from(a in Acquisition,
      where: is_nil(a.root),
      where:
        a.id in subquery(from(t in "tombstones", select: t.res_id)) or
          a.id in subquery(from(r in "recycled_res", select: r.res_id))
    )
  end

  defp dead(:tombstones) do
    from(a in Acquisition,
      where: is_nil(a.root),
      where: a.id in subquery(from(t in "tombstones", select: t.res_id))
    )
  end

  defp dead(:recycled_res) do
    from(a in Acquisition,
      where: is_nil(a.root),
      where: a.id in subquery(from(r in "recycled_res", select: r.res_id))
    )
  end

  defp kept_acquisitions(inbox?) do
    dead_ids = from(a in dead(), select: a.id)
    base = from(a in Acquisition, where: a.id not in subquery(dead_ids))

    if inbox?,
      do: from(a in base, where: is_nil(a.root)),
      else: from(a in base, where: not is_nil(a.root))
  end

  defp files do
    root = Storage.root()
    kept = MapSet.new(Repo.all(from(a in kept_acquisitions(true), select: a.location)))

    presentation =
      root
      |> Path.join("presentation/**")
      |> Path.wildcard(match_dot: true)
      |> Enum.filter(&File.regular?/1)
      |> Enum.map(&Path.relative_to(&1, root))

    held = Enum.reject(Ingest.laid_out(root), &MapSet.member?(kept, &1))

    presentation ++ held
  end

  defp stars do
    Repo.all(
      from(s in "stars",
        join: r in "res",
        on: r.id == s.res_id,
        left_join: k in "artist_keys",
        on: k.artist_id == s.res_id,
        group_by: [s.principal_id, s.res_id, s.starred_at, r.kind],
        select: %{
          principal_id: type(s.principal_id, Ecto.UUID),
          res_id: type(s.res_id, Ecto.UUID),
          starred_at: s.starred_at,
          kind: r.kind,
          keys: fragment("array_remove(array_agg(?), NULL)", k.key)
        }
      )
    )
  end

  defp decisions do
    Repo.all(
      from(d in "duplicate_candidates",
        join: p in "principals",
        on: p.id == d.decided_by,
        where: p.role != "system",
        select: %{
          decision: d.decision,
          signal: d.signal,
          left: fragment("(SELECT min(nomen_string) FROM nomens WHERE res_id = ?)", d.left_id),
          right: fragment("(SELECT min(nomen_string) FROM nomens WHERE res_id = ?)", d.right_id),
          decided_at: d.decided_at
        }
      )
    )
  end

  defp artist_for([]), do: nil

  defp artist_for(keys) do
    from(k in "artist_keys",
      where: k.key in ^keys and not is_nil(k.artist_id),
      select: type(k.artist_id, Ecto.UUID),
      distinct: true
    )
    |> Repo.all()
    |> case do
      [] ->
        nil

      [artist] ->
        artist

      several ->
        raise "the keys #{inspect(keys)} name #{length(several)} artists: #{inspect(several)}"
    end
  end

  defp states do
    Repo.all(from(a in Acquisition, group_by: a.state, select: {a.state, count(a.id)}))
    |> Map.new()
  end

  defp unfinished_jobs do
    from(j in Oban.Job, where: j.state in @unfinished_jobs)
  end
end
