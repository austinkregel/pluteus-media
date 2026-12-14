defmodule Pluteus.Presentation do
  @moduledoc """
  The derived artefacts surfaces display ([spec-10] §11).

  A surface asks for one by subject and profile name. The result is a row or nil.
  Absence is answered on the wire as a 2xx (§11.6).

  **Bytes live under a `presentation/` prefix.** `Pluteus.Ingest.find_stray_bytes/1`
  walks exactly `XX/YY/<uuid>`; a presentation location is one segment deeper, so it
  is not reported as unaccounted bytes.

  Nothing here is backed up (spec-01 §13.7). Everything here is regenerable from the
  asset it names.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Presentation.Asset
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Registry
  alias Pluteus.Presentation.Waveform
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Workers.GeneratePresentationAsset

  @typedoc """
  An artefact held, or the state of its absence (spec-01 §5.2): a tool tried and failed
  to make it, source bytes exist and it is not yet made, or there are no source bytes.
  """
  @type state ::
          {:held, Asset.t()} | {:absent, String.t()}

  @doc """
  The artefact for one subject, profile and ordinal, or nil.

  Reading does not mark it served; `serve/2` does. Only an artefact made by the current
  tool version is returned (§11.1).
  """
  @spec get(Ecto.UUID.t(), String.t(), non_neg_integer()) :: Asset.t() | nil
  def get(subject_id, profile, ordinal \\ 0) do
    Repo.one(
      from p in current([profile]),
        where: p.subject_id == ^subject_id and p.profile == ^profile and p.ordinal == ^ordinal
    )
  end

  defp current(profiles),
    do: from(p in Asset, where: p.tool_version_id in ^current_tool_versions(profiles))

  @doc """
  One artefact, or the state of its absence.
  """
  @spec state(Ecto.UUID.t(), String.t(), non_neg_integer()) :: state()
  def state(subject_id, profile, ordinal \\ 0) do
    case get(subject_id, profile, ordinal) do
      %Asset{} = held -> {:held, held}
      nil -> {:absent, absence(subject_id, [profile], ordinal)}
    end
  end

  @doc """
  One profile's artefact of each subject, or the state of its absence, in a bounded
  number of queries.
  """
  @spec states([Ecto.UUID.t()], String.t()) :: %{Ecto.UUID.t() => state()}
  def states([], _profile), do: %{}

  def states(subject_ids, profile) do
    held = for_subjects(subject_ids, profile)
    unheld = Enum.reject(subject_ids, &Map.has_key?(held, &1))
    failed = failed_among(unheld, [profile], 0)
    sourced = sources_for(unheld)

    Map.new(subject_ids, fn id ->
      cond do
        Map.has_key?(held, id) -> {id, {:held, held[id]}}
        MapSet.member?(failed, id) -> {id, {:absent, "attempted_failed"}}
        Map.has_key?(sourced, id) -> {id, {:absent, "not_yet_examined"}}
        true -> {id, {:absent, "not_held"}}
      end
    end)
  end

  @doc """
  Why an artefact of any of the profiles named is not held, at one ordinal.

  Checked in order: a tool's failed attempt, then source bytes with no artefact yet, then
  no source bytes. No source bytes means the holding is described, not held (spec-01 §5.2).
  """
  @spec absence(Ecto.UUID.t(), [String.t()], non_neg_integer()) :: String.t()
  def absence(subject_id, profiles, ordinal) do
    cond do
      failed?(subject_id, profiles, ordinal) -> "attempted_failed"
      source_for(subject_id) -> "not_yet_examined"
      true -> "not_held"
    end
  end

  @doc """
  Whether a tool tried to make an artefact of any of the profiles named, at one ordinal,
  and failed, with the finding not cleared.

  A finding is matched on subject, profile and ordinal (§11.6). Only a finding at the
  current tool version counts (§5.2, spec-04 §9).
  """
  @spec failed?(Ecto.UUID.t(), [String.t()], non_neg_integer()) :: boolean()
  def failed?(subject_id, profiles, ordinal),
    do: MapSet.member?(failed_among([subject_id], profiles, ordinal), subject_id)

  @doc """
  The latest finding that makes an artefact *attempted, failed*, or nil.
  """
  @spec failure(Ecto.UUID.t(), [String.t()], non_neg_integer()) :: Finding.t() | nil
  def failure(subject_id, profiles, ordinal) do
    Repo.one(
      from f in failures([subject_id], profiles, ordinal), order_by: [desc: f.id], limit: 1
    )
  end

  defp failed_among([], _profiles, _ordinal), do: MapSet.new()

  defp failed_among(subject_ids, profiles, ordinal) do
    MapSet.new(
      Repo.all(
        from f in failures(subject_ids, profiles, ordinal), distinct: true, select: f.input_id
      )
    )
  end

  defp failures(subject_ids, profiles, ordinal) do
    from f in failures(subject_ids, profiles),
      where: fragment("(?->>'ordinal')::integer", f.detail) == ^ordinal
  end

  defp failures(subject_ids, profiles) do
    from f in Finding,
      where: f.input_id in ^subject_ids and is_nil(f.cleared_at),
      where: fragment("?->>'profile'", f.detail) in ^profiles,
      where: f.tool_version_id in ^current_tool_versions(profiles)
  end

  # The version each profile's tool is at, as recorded. A version nothing has been made
  # or failed at has no row yet, and so nothing made or failed at it.
  defp current_tool_versions(profiles) do
    tools =
      profiles
      |> Enum.map(fn name ->
        {:ok, declared} = Registry.profile(name)
        Generate.tool(declared)
      end)
      |> Enum.uniq()

    named = Enum.map(tools, fn {tool, _version} -> tool end)

    for %ToolVersion{id: id, tool: tool, version: version} <-
          Repo.all(from t in ToolVersion, where: t.tool in ^named),
        {tool, version} in tools,
        do: id
  end

  @doc """
  Queues generation of one artefact where there are source bytes to make it from.

  Returns `:attempted_failed` without queuing where a tool has failed at it, and
  `:nothing_to_generate` where there are no source bytes (§11.6). The job's uniqueness
  prevents a second copy from being queued.
  """
  @spec ask(Ecto.UUID.t(), String.t(), non_neg_integer()) ::
          :queued | :nothing_to_generate | :attempted_failed
  def ask(subject_id, profile, ordinal \\ 0) do
    cond do
      failed?(subject_id, [profile], ordinal) ->
        :attempted_failed

      source_for(subject_id) == nil ->
        :nothing_to_generate

      true ->
        {:ok, _job} = GeneratePresentationAsset.queue(subject_id, profile, ordinal)
        :queued
    end
  end

  @doc """
  Subscribes the caller to `{:presentation, subject_id}` whenever an attempt to make an
  artefact of a subject ends, made or not.
  """
  @spec subscribe() :: :ok
  def subscribe, do: Phoenix.PubSub.subscribe(Pluteus.PubSub, "presentation")

  @doc """
  Says that an attempt to make an artefact of a subject has ended, made or not.
  """
  @spec broadcast(Ecto.UUID.t()) :: :ok
  def broadcast(subject_id),
    do: Phoenix.PubSub.broadcast(Pluteus.PubSub, "presentation", {:presentation, subject_id})

  @doc """
  Every artefact held of one part of a subject, keyed by profile.
  """
  @spec for_ordinal(Ecto.UUID.t(), non_neg_integer()) :: %{String.t() => Asset.t()}
  def for_ordinal(subject_id, ordinal) do
    Map.new(
      Repo.all(
        from p in current(Registry.profile_names()),
          where: p.subject_id == ^subject_id and p.ordinal == ^ordinal
      ),
      &{&1.profile, &1}
    )
  end

  @doc """
  One profile's artefacts of a subject: those held, keyed by ordinal, and the ordinals a
  tool tried to make and could not.
  """
  @spec ordinals(Ecto.UUID.t(), String.t()) :: %{
          held: %{non_neg_integer() => Asset.t()},
          failed: MapSet.t(non_neg_integer())
        }
  def ordinals(subject_id, profile) do
    held =
      Repo.all(
        from p in current([profile]),
          where: p.subject_id == ^subject_id and p.profile == ^profile
      )

    failed =
      Repo.all(
        from f in failures([subject_id], [profile]),
          select: fragment("(?->>'ordinal')::integer", f.detail)
      )

    %{held: Map.new(held, &{&1.ordinal, &1}), failed: MapSet.new(failed)}
  end

  @doc """
  Every artefact of one profile across many subjects, keyed by subject.
  """
  @spec for_subjects([Ecto.UUID.t()], String.t()) :: %{Ecto.UUID.t() => Asset.t()}
  def for_subjects([], _profile), do: %{}

  def for_subjects(subject_ids, profile) do
    Map.new(
      Repo.all(
        from p in current([profile]),
          where: p.subject_id in ^subject_ids and p.profile == ^profile and p.ordinal == 0,
          select: {p.subject_id, p}
      )
    )
  end

  @doc """
  Every artefact held for a subject, whatever its profile.
  """
  @spec for_subject(Ecto.UUID.t()) :: [Asset.t()]
  def for_subject(subject_id) do
    Repo.all(
      from p in current(Registry.profile_names()),
        where: p.subject_id == ^subject_id,
        order_by: [p.profile, p.ordinal]
    )
  end

  @doc """
  Records an artefact whose bytes are already stored.

  A row for the same subject, profile and ordinal is replaced. The artefact is recorded
  as made by the current tool version of its profile.
  """
  @spec record(map()) :: {:ok, Asset.t()} | {:error, Ecto.Changeset.t()}
  def record(attrs) do
    %Asset{}
    |> Asset.changeset(Map.put(attrs, :tool_version_id, made_by(attrs[:profile])))
    |> Repo.insert(
      on_conflict:
        {:replace,
         [
           :location,
           :media_type,
           :size,
           :digest,
           :digest_algorithm,
           :width,
           :height,
           :descriptor,
           :source_asset_id,
           :source_digest,
           :tool_version_id,
           :generated_at,
           :last_served_at,
           :updated_at
         ]},
      conflict_target: [:subject_id, :profile, :ordinal]
    )
  end

  # A profile the registry does not name is made by nothing, and the changeset refuses
  # it naming the profile.
  defp made_by(profile) do
    case Registry.profile(profile) do
      {:ok, declared} ->
        {tool, version} = Generate.tool(declared)
        {:ok, made_by} = Annotations.record_tool_version(tool, version)
        made_by.id

      :error ->
        nil
    end
  end

  @doc """
  Marks an artefact as served now. Eviction orders by this time (§11.6).
  """
  @spec serve(Asset.t(), DateTime.t()) :: {:ok, Asset.t()} | {:error, Ecto.Changeset.t()}
  def serve(%Asset{} = asset, now \\ DateTime.utc_now()) do
    asset
    |> Ecto.Changeset.change(last_served_at: now)
    |> Repo.update()
  end

  @doc """
  Removes an artefact's row, then its bytes.
  """
  @spec discard(Asset.t()) :: :ok
  def discard(%Asset{} = asset) do
    {1, _} =
      Repo.delete_all(
        from p in Asset,
          where:
            p.subject_id == ^asset.subject_id and p.profile == ^asset.profile and
              p.ordinal == ^asset.ordinal
      )

    Storage.delete(asset.location)

    :ok
  end

  @doc """
  Removes every artefact of the given res, and their bytes, including derivatives of
  it (spec-01 §13.7).
  """
  @spec discard_for([Ecto.UUID.t()]) :: non_neg_integer()
  def discard_for([]), do: 0

  def discard_for(res_ids) do
    held =
      Repo.all(
        from p in Asset,
          where: p.subject_id in ^res_ids or p.source_asset_id in ^res_ids,
          select: {p.subject_id, p.profile, p.ordinal, p.location}
      )

    for {_subject, _profile, _ordinal, location} <- held, do: Storage.delete(location)

    {removed, _} =
      Repo.delete_all(
        from p in Asset, where: p.subject_id in ^res_ids or p.source_asset_id in ^res_ids
      )

    removed
  end

  @doc """
  Where an artefact's bytes lie.

  Derived from subject, profile and ordinal, so regenerating an artefact overwrites its
  bytes. The first two segments shard on the subject as `Pluteus.Ingest.location_for/1`
  does, under a `presentation/` head.
  """
  @spec location_for(Ecto.UUID.t(), String.t(), non_neg_integer(), String.t()) :: String.t()
  def location_for(subject_id, profile, ordinal, extension) do
    hex = String.replace(subject_id, "-", "")

    Path.join([
      "presentation",
      String.slice(hex, -2, 2),
      String.slice(hex, -4, 2),
      "#{subject_id}-#{profile}-#{ordinal}.#{extension}"
    ])
  end

  @doc """
  Whether an artefact was made from source bytes with this digest.
  """
  @spec current?(Asset.t(), String.t()) :: boolean()
  def current?(%Asset{source_digest: source_digest}, digest_now),
    do: source_digest == digest_now

  @doc """
  The coarsest waveform profile that supports this many points per second (§11.4,
  criterion 30), or nil where none does.

  Where two profiles reach the zoom equally, the one generated at ingest (§20) is chosen.
  """
  @spec waveform_for_zoom(number(), non_neg_integer()) :: map() | nil
  def waveform_for_zoom(points_per_second, duration_ms) do
    at_ingest = Registry.generated_at_ingest()

    [Registry.waveform_overview() | Registry.waveform_detail()]
    |> Enum.filter(&Waveform.supports_zoom?(resolution_of(&1, duration_ms), points_per_second))
    |> Enum.min_by(
      fn profile ->
        {Waveform.resolution(resolution_of(profile, duration_ms)),
         if(Map.fetch!(profile, "name") in at_ingest, do: 0, else: 1)}
      end,
      fn -> nil end
    )
  end

  defp resolution_of(profile, duration_ms), do: Map.put(profile, "duration_ms", duration_ms)

  @doc """
  Whether a held artefact can be drawn at this zoom (criterion 30).
  """
  @spec supports_zoom?(Asset.t(), number()) :: boolean()
  def supports_zoom?(%Asset{descriptor: descriptor}, points_per_second),
    do: Waveform.supports_zoom?(descriptor, points_per_second)

  @doc """
  The profile an OpenSubsonic `size` maps to (spec-07 §6.7, §11.1).
  """
  @spec profile_for_size(pos_integer() | nil) :: map()
  def profile_for_size(size), do: Registry.image_profile_for_size(size)

  @doc """
  What the bytes behind a res are: the broad class (spec-04 §5.3) and, for a companion,
  its kind (§4.6). Nil where no bytes are placed.
  """
  @spec classification(Ecto.UUID.t()) :: {atom(), String.t() | nil} | nil
  def classification(res_id), do: classifications([res_id])[res_id]

  @doc """
  `classification/1` of each res named, in a bounded number of queries. A res with no
  bytes placed is absent from the answer.
  """
  @spec classifications([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => {atom(), String.t() | nil}}
  def classifications(res_ids) do
    items = items_of(res_ids)

    # Earliest last, so the map keeps the first acquisition of each item.
    classes =
      Map.new(
        Repo.all(
          from a in Acquisition,
            where: a.digital_item_id in ^Enum.uniq(Map.values(items)),
            order_by: [desc: a.id],
            select: {a.digital_item_id, {a.media_class, a.companion_kind}}
        )
      )

    for {id, item} <- items, Map.has_key?(classes, item), into: %{}, do: {id, classes[item]}
  end

  # A manifestation, a digital item or an asset each name one holding, and everything
  # here hangs off its digital item. Where a res names more than one item, the first
  # minted is used.
  defp items_of([]), do: %{}

  defp items_of(res_ids) do
    asked = MapSet.new(res_ids)

    Repo.all(
      from d in DigitalItem,
        left_join: a in Pluteus.Catalog.Asset,
        on: a.digital_item_id == d.id,
        where: d.manifestation_id in ^res_ids or d.id in ^res_ids or a.id in ^res_ids,
        select: {d.id, d.manifestation_id, a.id}
    )
    |> Enum.flat_map(fn {item, manifestation, asset} ->
      for id <- [item, manifestation, asset], MapSet.member?(asked, id), do: {id, item}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, items} -> {id, Enum.min(items)} end)
  end

  @doc """
  The asset a derivative of this res would be generated from, or nil.

  The holding's Normalized master, or nil where it has none (spec-01 §5.2).
  """
  @spec source_for(Ecto.UUID.t()) :: Pluteus.Catalog.Asset.t() | nil
  def source_for(res_id), do: sources_for([res_id])[res_id]

  @doc """
  `source_for/1` of each res named, in a bounded number of queries. A res with no master
  is absent from the answer.
  """
  @spec sources_for([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Pluteus.Catalog.Asset.t()}
  def sources_for(res_ids) do
    items = items_of(res_ids)

    # Earliest last, so the map keeps the first master of each item.
    masters =
      Map.new(
        Repo.all(
          from a in Pluteus.Catalog.Asset,
            join: r in AssetRole,
            on: r.asset_id == a.id and r.role_class == :normalized,
            where: a.digital_item_id in ^Enum.uniq(Map.values(items)),
            where: a.id not in subquery(from(b in RecycledRes, select: b.res_id)),
            where: a.id not in subquery(from(t in Tombstone, select: t.res_id)),
            order_by: [desc: a.id],
            select: {a.digital_item_id, a}
        )
      )

    for {id, item} <- items, Map.has_key?(masters, item), into: %{}, do: {id, masters[item]}
  end

  @doc """
  Whether a profile applies to this subject (§11.1).

  Each profile names the broad classes it applies to. A subject with no bytes placed
  applies to no profile. A profile naming `pictured_classes` applies to a holding of one
  of those classes only where the bytes it would be drawn from carry a picture.
  """
  @spec applies?(map(), Ecto.UUID.t()) :: boolean()
  def applies?(profile, subject_id),
    do: MapSet.member?(applicable([subject_id], profile), subject_id)

  @doc """
  Which of the subjects named a profile applies to, in a bounded number of queries.
  """
  @spec applicable([Ecto.UUID.t()], map()) :: MapSet.t(Ecto.UUID.t())
  def applicable(subject_ids, profile) do
    classes = classifications(subject_ids)
    pictured = Map.get(profile, "pictured_classes", [])

    by_picture =
      for {id, {class, nil}} <- classes,
          Atom.to_string(class) in pictured,
          Atom.to_string(class) not in Map.fetch!(profile, "classes"),
          do: id

    carrying = pictured_among(by_picture)

    for {id, classification} <- classes,
        serves?(profile, classification, MapSet.member?(carrying, id)),
        into: MapSet.new(),
        do: id
  end

  defp serves?(profile, {:companion, kind}, _carrying),
    do: kind in Map.fetch!(profile, "companion_kinds")

  defp serves?(profile, {class, _no_kind}, carrying) do
    class = Atom.to_string(class)

    class in Map.fetch!(profile, "classes") or
      (class in Map.get(profile, "pictured_classes", []) and carrying)
  end

  @doc """
  What a holding's cover is drawn from at one profile, and where that came from.

  A companion cover held beside the holding, or under its grouping work, is used
  ([spec-10] §12.2). Otherwise the picture in the holding's own file is used where the
  profile applies to it (§11.2). Nil where neither exists.
  """
  @spec cover(String.t(), Ecto.UUID.t(), Ecto.UUID.t() | nil) ::
          {:companion | :file, Ecto.UUID.t()} | nil
  def cover(profile_name, manifestation_id, grouping_work_id) do
    case Cover.for_manifestation(manifestation_id, grouping_work_id) do
      nil ->
        {:ok, profile} = Registry.profile(profile_name)
        if applies?(profile, manifestation_id), do: {:file, manifestation_id}

      companion ->
        {:companion, companion}
    end
  end

  # Reads the attached picture from the probe of each source master.
  defp pictured_among([]), do: MapSet.new()

  defp pictured_among(subject_ids) do
    sources = sources_for(subject_ids)
    probes = Annotations.current_bodies(Enum.map(Map.values(sources), & &1.id), "probe")

    for {id, source} <- sources,
        Streams.attached_picture(probes[source.id]) != nil,
        into: MapSet.new(),
        do: id
  end
end
