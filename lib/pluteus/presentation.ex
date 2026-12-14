defmodule Pluteus.Presentation do
  @moduledoc """
  The derived artefacts surfaces display ([spec-10] §11).

  A surface asks for one by subject and profile name. What comes back is a row or
  nothing, and nothing is not an error (§11.6): the caller decides whether to queue
  generation, and either absence — with a source to generate from, or without one —
  is answered on the wire as a 2xx.

  **Bytes live under a `presentation/` prefix.** `Pluteus.Ingest.find_stray_bytes/1`
  walks exactly `XX/YY/<uuid>` and reports anything it finds there that no holding
  accounts for; a presentation location is one segment deeper and matches neither
  its glob nor its layout, so a cache fill is never reported as unaccounted bytes.

  Nothing here is backed up (spec-01 §13.7). Everything here is regenerable from the
  asset it names, which is what makes eviction safe.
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
  An artefact held, or the state of its absence in §5.2's vocabulary: a tool tried to
  make it and could not, there are bytes to make it from and nothing has yet, or there
  are no bytes to make it from (spec-01 §5.2).
  """
  @type state ::
          {:held, Asset.t()} | {:absent, String.t()}

  @doc """
  The artefact for one subject and profile, or nil.

  Reading does not mark it served: `serve/1` does, so that a lookup made to decide
  whether to generate does not reorder the eviction queue.

  Only an artefact made by the version of the tool making the profile now is held. One
  an earlier version made is stale (§11.1), and is replaced when it is made again.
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
  number of queries however many subjects there are: what a page of pictures needs.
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

  Three absences, in the order the facts settle them. A tool that tried and could not is
  what a finding records, so it outranks the absence of an artefact; bytes to make it
  from mean nothing has made it yet; no bytes at all means the household describes the
  holding and does not hold it (spec-01 §5.2).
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
  and could not, with the finding saying so still open.

  A finding names the artefact it is about by all three of the columns that identify one
  (§11.6), so a page that could not be made says nothing about the next page. Only a
  finding at the version of the tool making the profile now counts (§5.2): a failure at
  an earlier version says nothing about what this one would make (spec-04 §9).
  """
  @spec failed?(Ecto.UUID.t(), [String.t()], non_neg_integer()) :: boolean()
  def failed?(subject_id, profiles, ordinal),
    do: MapSet.member?(failed_among([subject_id], profiles, ordinal), subject_id)

  @doc """
  The finding that makes an artefact *attempted, failed*, the latest where there are
  several, or nil where it is not: what a surface says the reason with.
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
  Asks for one artefact to be made, where there are bytes to make it from.

  Queued rather than made here: a surface cannot wait on an encode, and the job's
  uniqueness is what keeps two people opening one holding from making it twice. A
  subject with nothing to generate from queues nothing, which is the same answer the
  wire gives in that situation (§11.6).

  An artefact a tool tried to make and could not is not asked for again: the same bytes
  at the same version give the same answer, so a person clearing the finding, or a new
  version of the tool, is what says to try once more.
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

  A surface showing page *n* of a container of pages needs to know which of §20's
  graded widths are there before it draws the page, and the whole ladder is one
  query rather than a query per step of it.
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

  A page of tiles needs one query for its images, not one per tile.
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

  Writing the row after the bytes is what keeps the invariant the schema rests on:
  a row exists only where the bytes do. A regeneration replaces the row for the same
  subject, profile and ordinal, because the location derives from those three and the
  new bytes are already at it.

  The artefact is recorded as made by the version of the tool making its profile now,
  since that is the only version anything here makes.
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
  Marks an artefact as served now, which is the order §11.6 evicts in.
  """
  @spec serve(Asset.t(), DateTime.t()) :: {:ok, Asset.t()} | {:error, Ecto.Changeset.t()}
  def serve(%Asset{} = asset, now \\ DateTime.utc_now()) do
    asset
    |> Ecto.Changeset.change(last_served_at: now)
    |> Repo.update()
  end

  @doc """
  Removes an artefact's row and its bytes.

  The row goes first. A row with no bytes would be served as present and answer an
  empty body; bytes with no row are reclaimed by the next eviction pass, so the
  order that survives a crash halfway is this one.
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
  Removes every artefact of the given res, and their bytes.

  Purging a res takes its derivatives with it (spec-01 §13.7): they are regenerable
  from bytes that are themselves going.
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

  Derived from the three columns that identify it, so regenerating one writes over
  what it replaces rather than accumulating. The first two segments shard on the
  subject the way `Pluteus.Ingest.location_for/1` shards on an identifier, and the
  `presentation/` head is what keeps the path out of the holdings layout.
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
  Whether an artefact still describes the bytes it was made from.

  A source whose digest has moved has been re-encoded or replaced, and an artefact
  drawn from what it used to be is stale. Normalization replacing a master is the
  ordinary way this happens.
  """
  @spec current?(Asset.t(), String.t()) :: boolean()
  def current?(%Asset{source_digest: source_digest}, digest_now),
    do: source_digest == digest_now

  @doc """
  The profile to serve a waveform at, for a surface that wants this many points per
  second (§11.4, criterion 30).

  The coarsest profile that supports the zoom, because a coarser one would have to be
  stretched. Nil where no profile reaches it: a surface asking for finer than anything
  measured is told so rather than handed an artefact to interpolate, since decimating
  a stored waveform is a coarser view of the same shape and interpolating one draws a
  shape the audio does not have.

  Where two profiles reach the zoom equally — which happens for a short recording,
  whose fixed-count overview is as dense as a rate-based detail — the one §20 generates
  at ingest wins, because it is already there and the other would be encoded to say the
  same thing.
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
  Whether an artefact a surface holds can be drawn at this zoom without inventing
  anything (criterion 30).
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
  What the bytes behind a res turned out to be: the broad class spec-04 §5.3 recorded,
  and for a companion the kind §4.6 recognized it as. Nil where no bytes were placed.

  The kind refines the class because a companion's category *is* its kind (§6.3), and
  a cover and a lyrics file are as unalike as an image and a document. Without it,
  either every companion could have an image profile or none could.
  """
  @spec classification(Ecto.UUID.t()) :: {atom(), String.t() | nil} | nil
  def classification(res_id), do: classifications([res_id])[res_id]

  @doc """
  `classification/1` of each res named, in a bounded number of queries. A res with no
  bytes placed under it is not in the answer.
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

  # A manifestation, a digital item or an asset all name one holding, and everything
  # here hangs off its digital item. Resolving that first is what lets an asset be a
  # subject even where the asset asked about is not the one a derivative is drawn
  # from: a cover whose original was re-encoded is still the same holding. Where a res
  # names more than one, the first minted.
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

  The Normalized master, because a derivative should be drawn from the copy the
  deployment intends to keep reading. Its absence is what distinguishes an artefact
  waiting to be generated from one there is nothing to generate: a manifestation the
  household describes but holds no file for has neither (spec-01 §5.2).
  """
  @spec source_for(Ecto.UUID.t()) :: Pluteus.Catalog.Asset.t() | nil
  def source_for(res_id), do: sources_for([res_id])[res_id]

  @doc """
  `source_for/1` of each res named, in a bounded number of queries. A res with nothing
  to generate from is not in the answer.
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
  Whether a profile is one this subject can have at all (§11.1).

  §11 groups its artefacts by the kind of thing they are made from, and each profile
  names the broad classes it applies to. A waveform of a photograph is not an
  artefact that has not been generated yet; it is not an artefact.

  A subject whose class is unknown — nothing has been placed under it — applies to
  nothing, because there are no bytes to derive from.

  A profile naming `pictured_classes` applies to a holding of one of those classes only
  where the bytes it would be drawn from carry a picture of their own: an audiobook whose
  file embeds its cover has that cover in every graded width, and one whose file embeds
  none has no image at all rather than one still to be made.
  """
  @spec applies?(map(), Ecto.UUID.t()) :: boolean()
  def applies?(profile, subject_id),
    do: MapSet.member?(applicable([subject_id], profile), subject_id)

  @doc """
  Which of the subjects named a profile applies to, as `applies?/2` says of each, in a
  bounded number of queries however many there are.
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

  A cover held beside it, or the one worn by the work it is grouped under, is a companion
  ([spec-10] §12.2). Where neither is held, the picture the holding's own file carries is
  its cover wherever the profile applies to it (§11.2). Nil where it has neither.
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

  # Read from the probe of the master a derivative is drawn from, which is the copy
  # whose picture would be shown. A master nobody has probed is not yet examined, and
  # nothing is drawn from a picture nobody has seen.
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
