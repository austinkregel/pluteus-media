defmodule Pluteus.Annotations do
  @moduledoc """
  What a person asserts about a region and what code computes about one
  (spec-02).

  The two are one structure with different provenance and sharply different
  durability. Authored annotations are not regenerable, are backed up, survive
  the purge of what they were about, and are never superseded. Derived ones are
  regenerable by construction, go with their target, and are superseded by a
  newer run of the same tool over the same input.

  Supersession is decided by derivation identity alone (spec-02 §5.2). A
  confidence score in a body is never consulted: scores are not comparable
  across tools, often not across versions of one, and rarely calibrated.
  Superseded annotations are kept and identifiable rather than deleted.

  Authored annotations are household-visible, as names are (spec-01 §7.3), so
  nothing here filters by who is asking.
  """

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Pluteus.Annotations.Annotation
  alias Pluteus.Annotations.Derivation
  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Res
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Representation.Registry, as: FieldRegistry

  @doc """
  Records one run of a tool over an input.

  Takes `:tool`, `:version`, `:input_id`, `:parameters` and `:derived_at`, and
  optionally `:agent_id` for whoever ran it. The tool version is recorded the
  first time it is seen, which fixes its place in the order supersession reads.
  """
  @spec record_derivation(map()) :: {:ok, Derivation.t()} | {:error, term()}
  def record_derivation(attrs) do
    Multi.new()
    |> Multi.run(:tool_version, fn repo, _changes ->
      tool_version(repo, attrs[:tool], attrs[:version])
    end)
    |> Multi.run(:agent_kind, fn repo, _changes -> agent_kind(repo, attrs[:agent_id]) end)
    |> Multi.insert(:derivation, fn %{tool_version: tool_version, agent_kind: agent_kind} ->
      attrs =
        attrs
        |> Map.drop([:tool, :version])
        |> Map.put(:tool_version_id, tool_version.id)
        |> put_agent_kind(agent_kind)

      Derivation.changeset(%Derivation{}, attrs)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{derivation: derivation}} -> {:ok, derivation}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Records a tool's version the first time it is seen, before anything has been
  derived at it, and returns it. spec-04 §8.4 makes a newly reported version
  the moment everything analysed at an earlier one becomes due.
  """
  @spec record_tool_version(String.t(), String.t()) :: {:ok, ToolVersion.t()} | {:error, term()}
  def record_tool_version(tool, version), do: tool_version(Repo, tool, version)

  @doc """
  Records an address a derivation produced: a segment boundary, a detected
  scene, an OCR word position. Nothing authored may be anchored to one.
  """
  @spec derive_address(Ecto.UUID.t(), Ecto.UUID.t(), map()) ::
          {:ok, map()} | {:error, atom(), term(), map()}
  def derive_address(derivation_id, target_id, selector) do
    Catalog.create_address(target_id, Map.put(selector, :derivation_id, derivation_id))
  end

  @doc """
  Records an annotation.

  Give `:principal_id` for an authored one, with `:agent_id` where the
  principal asserted on someone's behalf, or `:derivation_id` for a derived one.
  Never both, never neither.
  """
  @spec annotate(map()) :: {:ok, Annotation.t()} | {:error, term()}
  def annotate(attrs) do
    Multi.new()
    |> Multi.insert(:res, Res.changeset(%Res{}, %{kind: :annotation}))
    |> Multi.run(:agent_kind, fn repo, _changes -> agent_kind(repo, attrs[:agent_id]) end)
    |> Multi.run(:absence_subject, fn repo, _changes -> absence_subject(repo, attrs) end)
    |> Multi.insert(:annotation, fn %{res: res, agent_kind: agent_kind} ->
      attrs = attrs |> Map.put(:id, res.id) |> put_agent_kind(agent_kind)
      Annotation.changeset(%Annotation{}, attrs)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{annotation: annotation}} -> {:ok, annotation}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  The run of a tool over an input that currently stands: the newest version,
  and of runs at that version the latest.
  """
  @spec current_derivation(String.t(), Ecto.UUID.t()) :: Derivation.t() | nil
  def current_derivation(tool, input_id) do
    Repo.one(
      from d in Derivation,
        join: t in assoc(d, :tool_version),
        where: t.tool == ^tool and d.input_id == ^input_id,
        order_by: [desc: t.sequence, desc: d.derived_at, desc: d.id],
        limit: 1
    )
  end

  @doc """
  Every annotation on a target that currently stands: every authored one, and
  each derived one whose derivation is still the current run of its tool over
  its input.
  """
  @spec current_on(Ecto.UUID.t()) :: [Annotation.t()]
  def current_on(target_id) do
    Repo.all(
      from a in Annotation,
        where: a.target_id == ^target_id,
        where: is_nil(a.derivation_id) or a.derivation_id in subquery(current_derivations())
    )
  end

  @doc """
  Every authored annotation on any of many targets, oldest first.

  A surface showing what people have marked in one holding asks about every region of
  it at once: a query per region would make the panel cost what the reading is long.
  """
  @spec authored_on_many([Ecto.UUID.t()]) :: [Annotation.t()]
  def authored_on_many([]), do: []

  def authored_on_many(target_ids) do
    Repo.all(
      from a in Annotation,
        where: a.target_id in ^target_ids and not is_nil(a.principal_id),
        order_by: [asc: a.inserted_at, asc: a.id]
    )
  end

  @doc """
  The current derived annotations of one type on any of many targets, as a query, for a
  reader wanting a part of each body rather than the whole of it.

  Which derivation is current is decided among the runs over the same inputs as
  the targets asked about, rather than among every run the deployment has ever
  recorded. The answer is the same either way — a run over other bytes could
  never supersede one of these — and the difference is what it costs: deciding
  it over the whole table reads and orders every derivation held, on a page that
  asked about the sixty rows it is drawing.
  """
  @spec current([Ecto.UUID.t()], String.t()) :: Ecto.Query.t()
  def current(target_ids, body_type) do
    asked = from a in Annotation, where: a.target_id in ^target_ids and a.body_type == ^body_type

    inputs =
      from d in Derivation, where: d.id in subquery(from(a in asked, select: a.derivation_id))

    from a in asked,
      where: a.derivation_id in subquery(current_derivations(inputs)),
      order_by: a.id
  end

  @doc """
  The current derived body of one type on each of many targets, keyed by
  target. A target with none is absent.
  """
  @spec current_bodies([Ecto.UUID.t()], String.t()) :: %{Ecto.UUID.t() => map()}
  def current_bodies([], _body_type), do: %{}

  def current_bodies(target_ids, body_type),
    do: Map.new(Repo.all(from a in current(target_ids, body_type), select: {a.target_id, a.body}))

  @doc """
  The current derived bodies of one type on each of many targets, kept apart by the tool
  that derived each, with that tool's version.

  Several tools may derive a body of one type over the same input — an in-process tool
  and the sidecar each write `measurements` of a track — and each body is that tool's
  account alone. A reader asking for one measure has to be able to say whose it wants,
  which `current_bodies/2`'s one body per target cannot answer. A target with none is
  absent.
  """
  @spec current_by_tool([Ecto.UUID.t()], String.t()) :: %{
          Ecto.UUID.t() => %{String.t() => %{version: String.t(), body: map()}}
        }
  def current_by_tool([], _body_type), do: %{}

  def current_by_tool(target_ids, body_type) do
    Repo.all(
      from a in current(target_ids, body_type),
        join: d in Derivation,
        on: d.id == a.derivation_id,
        join: v in assoc(d, :tool_version),
        select: {a.target_id, v.tool, v.version, a.body}
    )
    |> by_tool()
  end

  @doc """
  As `current_by_tool/2`, with each body cut down to the one key named. A body without the
  key is absent.
  """
  @spec current_by_tool([Ecto.UUID.t()], String.t(), String.t()) :: %{
          Ecto.UUID.t() => %{String.t() => %{version: String.t(), body: map()}}
        }
  def current_by_tool([], _body_type, _key), do: %{}

  def current_by_tool(target_ids, body_type, key) do
    Repo.all(
      from a in current(target_ids, body_type),
        join: d in Derivation,
        on: d.id == a.derivation_id,
        join: v in assoc(d, :tool_version),
        where: fragment("jsonb_exists(?, ?)", a.body, ^key),
        select: {a.target_id, v.tool, v.version, %{^key => fragment("?->?", a.body, ^key)}}
    )
    |> by_tool()
  end

  defp by_tool(rows) do
    rows
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {target, bodies} ->
      {target,
       Map.new(bodies, fn {_target, tool, version, body} ->
         {tool, %{version: version, body: body}}
       end)}
    end)
  end

  @doc """
  Every derived annotation on a target that a newer run has superseded. They
  are kept, so that a supersession can be reviewed before anything is deleted.
  """
  @spec superseded_on(Ecto.UUID.t()) :: [Annotation.t()]
  def superseded_on(target_id) do
    Repo.all(
      from a in Annotation,
        where: a.target_id == ^target_id,
        where: not is_nil(a.derivation_id),
        where: a.derivation_id not in subquery(current_derivations())
    )
  end

  @doc """
  Every annotation a tool produced at a version recorded before the given one:
  the set a re-derivation would redo.
  """
  @spec produced_before(String.t(), String.t()) :: [Annotation.t()]
  def produced_before(tool, version) do
    pivot = Repo.get_by!(ToolVersion, tool: tool, version: version)

    Repo.all(
      from a in Annotation,
        join: d in Derivation,
        on: d.id == a.derivation_id,
        join: t in ToolVersion,
        on: t.id == d.tool_version_id,
        where: t.tool == ^tool and t.sequence < ^pivot.sequence
    )
  end

  @doc """
  The regions the current run of a tool produced that contain the instant an
  authored address begins at.

  spec-02 §3.3 makes this a query rather than a stored reference, so that a
  re-segmentation moves the answer without ever moving what the person said.
  """
  @spec covering(Address.t(), String.t()) :: [Address.t()]
  def covering(%Address{selector_type: type} = authored, tool)
      when type in [:temporal, :spatiotemporal] do
    case current_derivation(tool, authored.target_id) do
      nil ->
        []

      %Derivation{id: derivation_id} ->
        Repo.all(
          from a in Address,
            where: a.derivation_id == ^derivation_id,
            where: a.target_id == ^authored.target_id,
            where: a.start_ms <= ^authored.start_ms and a.end_ms > ^authored.start_ms,
            order_by: a.start_ms
        )
    end
  end

  @doc """
  Assembles named measurements into a vector for distance computation.

  The layout — which names, in what order, over what range, at what weight — is
  the assembling component's and nobody else's (spec-02 §6.3). It is applied to
  the stored body, so changing it never reads the media again (§7). An array
  measurement contributes its elements in index order. A name the layout asks
  for and the body lacks raises: a missing measurement is meant to be visible.
  A measurement the layout does not ask for is ignored, so adding one to a body
  is an additive change.
  """
  @spec assemble(map(), [{String.t(), number(), number(), number()}]) :: [float()]
  def assemble(body, layout) do
    Enum.flat_map(layout, fn {name, low, high, weight} ->
      body
      |> Map.fetch!(name)
      |> List.wrap()
      |> Enum.map(&((&1 - low) / (high - low) * weight))
    end)
  end

  @doc """
  An annotation as it should be shown, including what it was about and where
  that stands now.

  A purged target is reported, not raised: an authored annotation outliving the
  thing it described is an orphan by design (spec-02 §8.1), and its target is
  named by identifier.
  """
  @spec present(Ecto.UUID.t()) :: map()
  def present(annotation_id) do
    annotation = Repo.get!(Annotation, annotation_id)

    %{
      id: annotation.id,
      body_type: annotation.body_type,
      body: annotation.body,
      provenance: provenance(annotation),
      target: describe_target(annotation.target_id)
    }
  end

  defp provenance(%Annotation{derivation_id: nil} = annotation) do
    %{authored_by: annotation.principal_id, on_behalf_of: annotation.agent_id}
  end

  defp provenance(%Annotation{derivation_id: derivation_id}) do
    derivation = Derivation |> Repo.get!(derivation_id) |> Repo.preload(:tool_version)

    %{
      tool: derivation.tool_version.tool,
      version: derivation.tool_version.version,
      parameters: derivation.parameters,
      derived_at: derivation.derived_at
    }
  end

  defp describe_target(target_id) do
    case Repo.get(Address, target_id) do
      %Address{} = address ->
        %{address: address_state(address), resource: describe_res(address.target_id)}

      nil ->
        %{resource: describe_res(target_id)}
    end
  end

  defp address_state(%Address{} = address) do
    address
    |> Map.from_struct()
    |> Map.drop([:__meta__, :target, :inserted_at, :updated_at])
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp describe_res(res_id) do
    case Lifecycle.state(res_id) do
      {:live, res} ->
        %{id: res.id, kind: res.kind, state: :live}

      {:recycled, res, recycling} ->
        %{id: res.id, kind: res.kind, state: :recycled, restorable_until: recycling.purge_after}

      {:purged, res, tombstone} ->
        %{id: res.id, kind: res.kind, state: :purged, purged_at: tombstone.purged_at}
    end
  end

  defp current_derivations do
    from d in Derivation,
      join: t in assoc(d, :tool_version),
      distinct: [t.tool, d.input_id],
      order_by: [desc: t.sequence, desc: d.derived_at, desc: d.id],
      select: d.id
  end

  # The same, decided only among the runs over the inputs some given derivations read.
  # A run supersedes another by tool and input, so narrowing to those inputs cannot
  # change which run wins — it changes how many rows have to be ordered to find out.
  defp current_derivations(among) do
    from d in current_derivations(),
      where: d.input_id in subquery(from(a in among, select: a.input_id))
  end

  # Validated before the lookup, so a missing version is refused as input
  # rather than reaching a query that cannot compare against nil.
  defp tool_version(repo, tool, version) do
    with %Ecto.Changeset{valid?: true} = changeset <-
           ToolVersion.changeset(%ToolVersion{}, %{tool: tool, version: version}),
         nil <- repo.get_by(ToolVersion, tool: tool, version: version) do
      repo.insert(changeset)
    else
      %Ecto.Changeset{} = invalid -> {:error, invalid}
      %ToolVersion{} = found -> {:ok, found}
    end
  end

  defp agent_kind(_repo, nil), do: {:ok, nil}

  defp agent_kind(repo, agent_id) do
    case repo.get(Res, agent_id) do
      nil -> {:error, :no_such_agent}
      %Res{kind: kind} -> {:ok, kind}
    end
  end

  defp put_agent_kind(attrs, nil), do: attrs
  defp put_agent_kind(attrs, kind), do: Map.put(attrs, :agent_kind, kind)

  # spec-02 §6.5. The registry names which kinds a field may be asserted about, so
  # "no assets" is refused about a work and accepted about a digital item. The
  # changeset checks the vocabulary; the kind needs the target, which is here.
  defp absence_subject(repo, attrs) do
    if attrs[:body_type] == Annotation.absence() do
      about(repo, attrs[:target_id], get_in(attrs, [:body, "field"]))
    else
      {:ok, nil}
    end
  end

  # A body naming no field is refused by the changeset, and a target that is not
  # there by the foreign key, so neither is decided here. Nor is a field outside
  # the vocabulary: the changeset owns that question and names the field in its
  # message, where a kind mismatch here would report the wrong thing.
  defp about(_repo, _target_id, field) when not is_binary(field), do: {:ok, nil}

  defp about(repo, target_id, field) do
    if FieldRegistry.named?(field) do
      about_kind(repo, target_id, field)
    else
      {:ok, nil}
    end
  end

  defp about_kind(repo, target_id, field) do
    case repo.get(Res, target_id) do
      nil ->
        {:ok, nil}

      %Res{kind: kind} ->
        if FieldRegistry.about?(field, kind),
          do: {:ok, kind},
          else: {:error, {:absence_not_about, field, kind}}
    end
  end
end
