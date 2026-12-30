defmodule Pluteus.Analysis do
  @moduledoc "Runs deriving tools over holdings and keeps what they measure."

  import Ecto.Query, only: [from: 2, where: 3]

  alias Pluteus.Actor
  alias Pluteus.Analysis.Analyser
  alias Pluteus.Analysis.Source
  alias Pluteus.Annotations
  alias Pluteus.Annotations.Derivation
  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Association
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Identify
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Probe
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Representation.Registry, as: FieldRegistry
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Sound

  @typedoc "One thing a tool is run over."
  @type input :: %{
          input_id: Ecto.UUID.t(),
          source_id: Ecto.UUID.t(),
          part_sequence: integer() | nil,
          stream: map() | nil,
          start_ms: non_neg_integer() | nil,
          end_ms: non_neg_integer() | nil
        }

  @typedoc "How one tool's analysis of an input ended."
  @type outcome :: {:ok, Derivation.t()} | :refused | :failed

  @doc "The analysers configured to run, by module."
  @spec analysers() :: [module()]
  def analysers, do: config(:analysers)

  @doc "The names of the tools producing a type of body, in the order a query prefers them."
  @spec preferred(String.t()) :: [String.t()]
  def preferred(body_type), do: Map.fetch!(config(:preferred), body_type)

  @doc "Asks an analyser what tools it runs and records their versions."
  @spec describe(module()) ::
          {:ok, Analyser.description()} | {:error, :transient | :permanent, term()}
  def describe(analyser) do
    with {:ok, %{tools: tools} = description} <- analyser.describe() do
      for %{name: name, version: version} <- tools do
        {:ok, _} = Annotations.record_tool_version(name, version)
      end

      {:ok, description}
    end
  end

  @doc "Every input analysis runs over."
  @spec inputs() :: [input()]
  def inputs, do: inputs_from(placed())

  defp placed do
    from a in Acquisition,
      join: s in Source,
      on: s.digital_item_id == a.digital_item_id,
      where: a.state == :placed and a.media_class in [:audio, :video],
      select: {struct(a, [:id, :digital_item_id, :media_class]), s.manifestation_id}
  end

  defp inputs_from(query) do
    placed = Repo.all(query)

    live =
      Lifecycle.live_among(
        Enum.flat_map(placed, fn {acquisition, manifestation_id} ->
          [acquisition.digital_item_id, manifestation_id]
        end)
      )

    held =
      Enum.filter(placed, fn {acquisition, manifestation_id} ->
        MapSet.member?(live, acquisition.digital_item_id) and
          MapSet.member?(live, manifestation_id)
      end)

    originals = originals_of(for {acquisition, _manifestation} <- held, do: acquisition.id)

    masters =
      Normalize.masters_of(for {acquisition, _m} <- held, do: acquisition.digital_item_id)

    gone = gone_from_a_library_root(Enum.map(masters, fn {_part, master} -> master.id end))

    analysable =
      Enum.filter(held, fn {acquisition, _manifestation_id} ->
        original = Map.fetch!(originals, acquisition.id)

        case Map.fetch(masters, {acquisition.digital_item_id, original.part_sequence}) do
          {:ok, master} -> not MapSet.member?(gone, master.id)
          :error -> false
        end
      end)

    manifestations = for {_acquisition, manifestation} <- analysable, do: manifestation
    addressed = live_addresses(Catalog.addresses_of_many(manifestations))
    extents = extents_on_many(manifestations)

    Enum.flat_map(analysable, fn {acquisition, manifestation_id} ->
      inputs_of(
        acquisition,
        manifestation_id,
        Map.fetch!(originals, acquisition.id),
        Map.get(addressed, manifestation_id, []),
        Map.get(extents, manifestation_id, [])
      )
    end)
  end

  defp gone_from_a_library_root(master_ids) do
    from(a in Acquisition,
      where: a.id in ^master_ids and not is_nil(a.missing_since),
      select: a.id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp live_addresses(addressed) do
    live =
      addressed
      |> Enum.flat_map(fn {_target, addresses} -> Enum.map(addresses, & &1.id) end)
      |> Lifecycle.live_among()

    Map.new(addressed, fn {target, addresses} ->
      {target, Enum.filter(addresses, &MapSet.member?(live, &1.id))}
    end)
  end

  defp originals_of(acquisition_ids) do
    Map.new(Repo.all(from a in Asset, where: a.id in ^acquisition_ids), &{&1.id, &1})
  end

  defp inputs_of(acquisition, manifestation_id, original, addressed, extents) do
    audio_tracks =
      Enum.filter(addressed, &(&1.selector_type == :track and &1.stream_kind == :audio))

    cond do
      audio_tracks != [] ->
        Enum.map(audio_tracks, &%{input(&1.id, acquisition, original) | stream: selector_of(&1)})

      extents != [] ->
        Enum.map(extents, fn {track_id, address} ->
          %{
            input(track_id, acquisition, original)
            | start_ms: address.start_ms,
              end_ms: address.end_ms
          }
        end)

      acquisition.media_class == :audio ->
        [input(whole_or_part(manifestation_id, acquisition, original), acquisition, original)]

      true ->
        []
    end
  end

  defp whole_or_part(manifestation_id, _acquisition, %Asset{part_sequence: nil}),
    do: manifestation_id

  defp whole_or_part(_manifestation_id, acquisition, %Asset{}), do: acquisition.id

  defp input(input_id, acquisition, original) do
    %{
      input_id: input_id,
      source_id: acquisition.digital_item_id,
      part_sequence: original.part_sequence,
      stream: nil,
      start_ms: nil,
      end_ms: nil
    }
  end

  defp extents_on_many([]), do: %{}

  defp extents_on_many(manifestation_ids) do
    cut =
      Repo.all(
        from a in Address,
          join: l in Association,
          on: l.subject_id == a.id and l.refinement == "extent-of",
          where: a.target_id in ^manifestation_ids and a.selector_type == :temporal,
          order_by: a.start_ms,
          select: {a.target_id, l.object_id, a}
      )

    live =
      cut
      |> Enum.flat_map(fn {_target, track, address} -> [track, address.id] end)
      |> Lifecycle.live_among()

    cut
    |> Enum.filter(fn {_target, track, address} ->
      MapSet.member?(live, track) and MapSet.member?(live, address.id)
    end)
    |> Enum.group_by(fn {target_id, _track, _address} -> target_id end, fn {_target, track,
                                                                            address} ->
      {track, address}
    end)
  end

  defp selector_of(%Address{} = address) do
    %{
      selector_type: :track,
      stream_kind: address.stream_kind,
      stream_language: address.stream_language,
      stream_disposition: address.stream_disposition,
      stream_channels: address.stream_channels,
      stream_ordinal: address.stream_ordinal
    }
  end

  @doc "The input with an identifier, or nil where it is no longer analysable."
  @spec input(Ecto.UUID.t()) :: input() | nil
  def input(input_id) do
    manifestations = [
      input_id | manifestations_with_part(input_id) ++ manifestations_addressed_by(input_id)
    ]

    placed()
    |> where([_a, s], s.manifestation_id in ^manifestations)
    |> inputs_from()
    |> Enum.find(&(&1.input_id == input_id))
  end

  defp manifestations_with_part(input_id) do
    Repo.all(
      from a in Acquisition,
        join: s in Source,
        on: s.digital_item_id == a.digital_item_id,
        where: a.id == ^input_id,
        select: s.manifestation_id
    )
  end

  defp manifestations_addressed_by(input_id) do
    extents =
      from l in Association,
        where: l.object_id == ^input_id and l.refinement == "extent-of",
        select: l.subject_id

    Repo.all(
      from a in Address,
        where: a.id == ^input_id or a.id in subquery(extents),
        distinct: true,
        select: a.target_id
    )
  end

  @doc "The inputs due for a tool at a version."
  @spec due(String.t(), String.t()) :: [input()]
  def due(tool_name, version) do
    for {input, _tools} <- due([%{name: tool_name, version: version}]), do: input
  end

  @doc "The inputs due for any of some tools, each with the tools it is due for."
  @spec due([Analyser.tool()]) :: [{input(), [Analyser.tool(), ...]}]
  def due(tools) do
    inputs = inputs()
    masters = Normalize.masters_of(inputs |> Enum.map(& &1.source_id) |> Enum.uniq())
    done = Enum.map(tools, &{&1, done_by(&1)})

    for input <- inputs,
        master = Map.fetch!(masters, {input.source_id, input.part_sequence}),
        [_ | _] = undone <- [undone(done, input, master)],
        do: {input, undone}
  end

  defp undone(done, input, master),
    do: for({tool, by_tool} <- done, not done?(by_tool, input, master), do: tool)

  defp done?({read, failed}, input, master) do
    MapSet.member?(failed, input.input_id) or
      MapSet.member?(read, {input.input_id, master.id})
  end

  defp done_by(%{name: name, version: version}) do
    tool_version = Repo.get_by!(ToolVersion, tool: name, version: version)

    read =
      MapSet.new(
        Repo.all(
          from d in Derivation,
            where: d.tool_version_id == ^tool_version.id,
            select: {d.input_id, fragment("?->>'asset'", d.parameters)}
        )
      )

    failed =
      MapSet.new(
        Repo.all(
          from f in Finding,
            where: f.stage == :analyse and f.tool_version_id == ^tool_version.id,
            where: is_nil(f.cleared_at),
            select: f.input_id
        )
      )

    {read, failed}
  end

  @doc "Runs an analyser's tools over one input at the versions they described, and records what each measured, or why it could not."
  @spec analyse(module(), input(), [Analyser.tool(), ...]) ::
          {:ok, %{String.t() => outcome()}}
          | {:error, :not_arrived}
          | {:error, :transient, term()}
  def analyse(analyser, input, tools) do
    master = Normalize.master_of(input.source_id, input.part_sequence)

    case read_at(master) do
      nil -> {:error, :not_arrived}
      location -> analyse_at(location, master, analyser, input, tools)
    end
  end

  defp read_at(master) do
    if Storage.library?(master.location),
      do: StorageServices.sound(master.id),
      else: master.location
  end

  defp analyse_at(location, master, analyser, input, tools) do
    case analyser.analyse(request(master, location, input, Enum.map(tools, & &1.name))) do
      {:ok, response} ->
        together(tools, &answered(accept(response, &1.name), &1, input, master))

      {:error, :permanent, reason} ->
        detail = FindingWords.cause(reason)
        together(tools, &fail(&1, input, "analysis_failed", true, detail, :failed))

      {:error, :transient, reason} ->
        {:error, :transient, reason}
    end
  end

  defp together(tools, record) do
    Repo.transaction(fn -> Map.new(tools, &{&1.name, record.(&1)}) end)
  end

  defp answered({:ok, measurements}, tool, input, master),
    do: record(tool, input, master, measurements)

  defp answered({:unmeasured, reason}, tool, input, _master) do
    fail(
      tool,
      input,
      "analysis_failed",
      true,
      FindingWords.cause(%{"detail" => reason}),
      :failed
    )
  end

  defp answered({:refused, reason}, tool, input, _master) do
    detail = Map.new(reason, fn {key, value} -> {Atom.to_string(key), value} end)
    fail(tool, input, "response_refused", true, detail, :refused)
  end

  @doc "Records that a transient failure was retried until the retries ran out."
  @spec exhausted([Analyser.tool(), ...], input(), term()) :: {:ok, %{String.t() => :failed}}
  def exhausted(tools, input, reason) do
    detail = FindingWords.cause(reason)
    together(tools, &fail(&1, input, "transient_failure_exhausted", false, detail, :failed))
  end

  @doc "What a response answers for one tool, where its schema version is known and its measurements are named."
  @spec accept(map(), String.t()) :: {:ok, map()} | {:unmeasured, map()} | {:refused, map()}
  def accept(%{"schema_version" => schema_version, "tools" => tools}, name)
      when is_map(tools) do
    if schema_version in config(:schema_versions),
      do: accept_answer(tools[name]),
      else: {:refused, %{unknown_schema_version: schema_version}}
  end

  def accept(response, _name), do: {:refused, %{malformed: Map.keys(response)}}

  defp accept_answer(%{"measurements" => %{} = measurements}) do
    case for {name, value} <- measurements,
             not (is_number(value) or is_binary(value)),
             do: name do
      [] -> {:ok, measurements}
      unnamed -> {:refused, %{not_a_named_value: unnamed}}
    end
  end

  defp accept_answer(%{"unmeasured" => %{} = reason}), do: {:unmeasured, reason}
  defp accept_answer(nil), do: {:refused, %{malformed: []}}
  defp accept_answer(%{} = answer), do: {:refused, %{malformed: Map.keys(answer)}}

  @doc "The request an analyser receives for an input, the tools to run over it and where its master is read."
  @spec request(Asset.t(), String.t(), input(), [String.t(), ...]) :: Analyser.request()
  def request(master, location, input, names) do
    %{
      path: Storage.path(location),
      tools: names,
      stream_index: stream_index(master, input.stream),
      start_ms: input.start_ms,
      end_ms: input.end_ms
    }
  end

  defp stream_index(_master, nil), do: nil

  defp stream_index(master, selector) do
    if Storage.library?(master.location) do
      acquisition = Repo.get!(Acquisition, master.id)
      Sound.index_as_sent(acquisition, index_of!(acquisition.probe, selector, master))
    else
      {:ok, probe} = Probe.probe(master.location)
      index_of!(probe, selector, master)
    end
  end

  defp index_of!(probe, selector, master) do
    case stream_index_in(probe, selector) do
      nil -> raise "no stream in #{master.location} is #{inspect(selector)}"
      index -> index
    end
  end

  @doc "The index in a probed file of the stream a `track` selector names, or nil."
  @spec stream_index_in(map(), map()) :: non_neg_integer() | nil
  def stream_index_in(probe, selector) do
    content =
      probe
      |> Identify.streams()
      |> Enum.with_index()
      |> Enum.filter(fn {stream, _index} -> stream["content"] end)

    selectors = content |> Enum.map(&elem(&1, 0)) |> Streams.track_selectors()

    case Enum.find_index(selectors, &(&1 == selector)) do
      nil -> nil
      position -> content |> Enum.at(position) |> elem(1)
    end
  end

  defp record(tool, input, master, measurements) do
    result = record_measurements(tool, input, master, measurements)
    record_undefined(tool, input, measurements)

    result
  end

  defp record_measurements(%{name: name, version: version}, input, master, measurements) do
    Actor.as(Principals.system!().id, fn ->
      {:ok, derivation} =
        Annotations.record_derivation(%{
          tool: name,
          version: version,
          input_id: input.input_id,
          parameters: %{
            "asset" => master.id,
            "start_ms" => input.start_ms,
            "end_ms" => input.end_ms
          },
          derived_at: DateTime.utc_now()
        })

      {:ok, _} =
        Annotations.annotate(%{
          target_id: input.input_id,
          body_type: "measurements",
          body: measurements,
          derivation_id: derivation.id
        })

      {:ok, derivation}
    end)
  end

  defp record_undefined(%{name: name, version: version}, input, measurements) do
    for field <- undefined(name, input.input_id, measurements) do
      Ingest.record_finding(%{
        stage: :analyse,
        kind: "measurement_undefined",
        permanent: true,
        detail: %{"field" => field},
        input_id: input.input_id,
        tool_version_id: Repo.get_by!(ToolVersion, tool: name, version: version).id
      })
    end
  end

  defp undefined(tool, input_id, measurements) do
    case Lifecycle.state(input_id) do
      {:live, %{kind: kind}} ->
        for descriptor <- FieldRegistry.derived_fields(kind),
            descriptor["derived"]["tool"] == tool,
            not Map.has_key?(measurements, descriptor["derived"]["key"]),
            do: descriptor["name"]

      {:recycled, _res, _recycling} ->
        []

      {:purged, _res, _tombstone} ->
        []
    end
  end

  defp fail(%{name: name, version: version}, input, kind, permanent, detail, outcome) do
    tool_version = Repo.get_by!(ToolVersion, tool: name, version: version)

    Ingest.record_finding(%{
      stage: :analyse,
      kind: kind,
      permanent: permanent,
      detail: detail,
      input_id: input.input_id,
      tool_version_id: tool_version.id
    })

    outcome
  end

  defp config(key), do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
