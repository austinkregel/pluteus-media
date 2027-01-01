defmodule Pluteus.Ingest.Place do
  @moduledoc "Places an identified acquisition in the catalog."

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Pluteus.Actor
  alias Pluteus.Annotations
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Representative
  alias Pluteus.Consumption.PlayQueue
  alias Pluteus.Consumption.PlayQueueEntry
  alias Pluteus.Events.ResumePosition
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Container
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Cue
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.IssuerKey
  alias Pluteus.Ingest.NarrationKey
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Ingest.Probe
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.ReleaseKey
  alias Pluteus.Ingest.SaidCover
  alias Pluteus.Ingest.SerialKey
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.Streams
  alias Pluteus.Ingest.TimeSpanKey
  alias Pluteus.Ingest.UntitledReading
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.PlatformEvents
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Orientation
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Storage.Direct

  @category_scheme "work-category"

  @doc "The scheme placement records work categories in."
  @spec category_scheme() :: String.t()
  def category_scheme, do: @category_scheme

  @doc "The association refinement linking a companion of a kind to what it describes."
  @spec companion_link(String.t()) :: String.t()
  def companion_link(kind) do
    Refinements.name!(String.replace(kind, "_", "-") <> "-of")
  end

  @doc "One pass of the place stage over every identified acquisition whose directory has settled."
  @spec place_due(Path.t()) :: [{Ecto.UUID.t(), term()}]
  def place_due(inbox), do: place_among(inbox, Acquisition)

  @doc "One pass of the place stage over those of the acquisitions named that are due."
  @spec place_due(Path.t(), [Ecto.UUID.t()]) :: [{Ecto.UUID.t(), term()}]
  def place_due(inbox, ids), do: place_among(inbox, from(a in Acquisition, where: a.id in ^ids))

  defp place_among(inbox, acquisitions) do
    blocked =
      from f in Finding,
        where: f.stage == :place and is_nil(f.cleared_at),
        select: f.acquisition_id

    due =
      Repo.all(
        from a in acquisitions,
          where: a.state == :identified,
          where: is_nil(a.inbox_released_at) or is_nil(a.root),
          where: a.id not in subquery(blocked),
          order_by: a.id,
          select: struct(a, [:id, :root, :inbox_directory])
      )

    unmounted =
      for name <- due |> Enum.map(& &1.root) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
          root = Library.root!(name),
          not Library.mounted?(root),
          do: root

    {attempts, _settled} =
      due
      |> Enum.reject(&(&1.root in Enum.map(unmounted, fn root -> root.name end)))
      |> Enum.flat_map_reduce(%{}, fn waiting, settled ->
        directory = {waiting.root, waiting.inbox_directory}
        settled = Map.put_new_lazy(settled, directory, fn -> settled?(inbox, waiting) end)
        {if(settled[directory], do: [{waiting.id, attempt(waiting.id)}], else: []), settled}
      end)

    raise_first_failure(attempts)
    Enum.each(unmounted, &Library.ensure_mounted!/1)
    for {id, {:done, outcome}} <- attempts, do: {id, outcome}
  end

  defp attempt(id) do
    {:done, Acquisition |> Repo.get!(id) |> place()}
  rescue
    error -> {:failed, error, __STACKTRACE__}
  end

  defp raise_first_failure(attempts) do
    failures = for {id, {:failed, error, stacktrace}} <- attempts, do: {id, error, stacktrace}

    for {id, error, stacktrace} <- failures do
      Logger.error("placing #{id}: " <> Exception.format(:error, error, stacktrace))
    end

    with [{_id, error, stacktrace} | _others] <- failures, do: reraise(error, stacktrace)
  end

  defp settled?(inbox, %Acquisition{root: nil, inbox_directory: directory}),
    do: directory_settled?(inbox, directory)

  defp settled?(_inbox, %Acquisition{root: name, inbox_directory: directory}),
    do: library_directory_settled?(Library.root!(name), directory)

  @doc "Whether nothing in a directory of a library root is still arriving."
  @spec library_directory_settled?(Library.Root.t(), String.t()) :: boolean()
  def library_directory_settled?(%Library.Root{} = root, directory) do
    pending_identification =
      from a in Acquisition,
        left_join: f in Finding,
        on:
          f.acquisition_id == a.id and f.stage in [:identify, :examine] and is_nil(f.cleared_at),
        where: a.root == ^root.name and a.inbox_directory == ^directory,
        where: is_nil(a.inbox_released_at),
        where: a.state in [:recorded, :stored] and is_nil(f.id)

    not Repo.exists?(pending_identification) and not waiting_in_root?(root, directory)
  end

  defp waiting_in_root?(root, directory) do
    case File.ls(Path.join(root.path, directory)) do
      {:ok, names} ->
        lying = Enum.map(names, &if(directory == ".", do: &1, else: Path.join(directory, &1)))
        adopted = adopted_among(root, lying)

        Enum.any?(
          lying,
          &(not MapSet.member?(adopted, &1) and not Registry.ignored?(&1) and
              match?({:ok, %File.Stat{type: :regular}}, Direct.lstat(Path.join(root.path, &1))))
        )

      {:error, :enoent} ->
        false
    end
  end

  defp adopted_among(root, paths) do
    from(a in Acquisition,
      where: a.root == ^root.name and a.inbox_path in ^paths,
      where: is_nil(a.inbox_released_at),
      select: a.inbox_path
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Whether nothing in an inbox directory is still arriving."
  @spec directory_settled?(Path.t(), String.t()) :: boolean()
  def directory_settled?(inbox, directory) do
    pending_identification =
      from a in Acquisition,
        left_join: f in Finding,
        on:
          f.acquisition_id == a.id and f.stage in [:identify, :examine] and is_nil(f.cleared_at),
        where: is_nil(a.root) and a.inbox_directory == ^directory,
        where: a.state in [:recorded, :stored] and is_nil(f.id)

    not Repo.exists?(pending_identification) and not waiting_in_inbox?(inbox, directory)
  end

  defp waiting_in_inbox?(inbox, directory) do
    case File.ls(Path.join(inbox, directory)) do
      {:ok, names} -> Enum.any?(names, &waiting?(inbox, directory, &1))
      {:error, :enoent} -> false
    end
  end

  defp waiting?(inbox, directory, name) do
    relative = if directory == ".", do: name, else: Path.join(directory, name)

    match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(inbox, relative))) and
      not Registry.ignored?(relative) and not answered?(relative)
  end

  defp answered?(relative) do
    Repo.exists?(
      from a in Acquisition,
        join: f in Finding,
        on: f.acquisition_id == a.id and f.stage == :examine and is_nil(f.cleared_at),
        where: is_nil(a.root) and a.inbox_path == ^relative
    )
  end

  @doc "Places one identified acquisition."
  @spec place(Acquisition.t()) :: :placed | :finding | :already_placed
  def place(%Acquisition{state: :placed}), do: :already_placed

  def place(%Acquisition{state: :identified} = acquisition) do
    measurement =
      case measured(acquisition) do
        {:ok, measurement} ->
          measurement

        {:error, {:changed_since_measured, _stat}} ->
          raise "the file of #{acquisition.id} changed in its library root after it was measured"
      end

    if measurement.digest != acquisition.digest do
      raise "the bytes of #{acquisition.id} changed after they were identified"
    end

    acquisition = %{acquisition | measurement: measurement}

    outcome =
      Actor.as(Principals.system!().id, fn ->
        contended_rows_in_order(acquisition)

        case place_as_before(acquisition) || place_by_class(acquisition) do
          :placed -> link_said_covers(acquisition)
          {:finding, kind, detail} -> record_finding(acquisition, kind, detail)
        end
      end)

    link_companions(acquisition.root, acquisition.inbox_directory)
    link_extras(acquisition.root, acquisition.inbox_directory)
    outcome
  end

  defp measured(%Acquisition{root: nil, location: location}), do: Catalog.measure(location)

  defp measured(%Acquisition{location: location} = acquisition),
    do:
      Catalog.measure_in_place(
        location,
        Map.take(acquisition, [:size, :mtime, :digest, :digest_algorithm])
      )

  defp contended_rows_in_order(acquisition) do
    {:ok, _} = Annotations.record_tool_version("ffprobe", Streams.ffprobe_version())

    case issued_date(acquisition) do
      nil -> :ok
      date -> time_span_for(date)
    end

    case issued?(acquisition) && issuer(acquisition) do
      nil -> :ok
      false -> :ok
      name -> issuer_for(name)
    end

    :ok
  end

  defp locked!(schema, field, key) do
    Repo.one!(from k in schema, where: field(k, ^field) == ^key, lock: "FOR UPDATE")
  end

  defp place_by_class(%Acquisition{media_class: :audio} = acquisition) do
    case category_of(acquisition) do
      "audiobook" -> place_narration(acquisition)
      "podcast_episode" -> place_by_itself(acquisition)
      _published_as_a_track -> place_released(acquisition)
    end
  end

  defp place_by_class(%Acquisition{media_class: :video} = acquisition),
    do: place_container(acquisition)

  defp place_by_class(%Acquisition{} = acquisition), do: place_by_itself(acquisition)

  defp issued?(%Acquisition{media_class: :audio} = acquisition),
    do: category_of(acquisition) != "podcast_episode"

  defp issued?(%Acquisition{}), do: false

  defp place_released(acquisition) do
    case cue_sheet_for(acquisition) do
      nil -> place_track(acquisition)
      cue -> place_from_sheet(acquisition, cue)
    end
  end

  defp place_from_sheet(acquisition, cue) do
    file_name = cue_file_name(acquisition)

    case Enum.filter(cue.tracks, &(&1.file == file_name)) do
      [_, _ | _] = held -> place_cue_release(acquisition, cue, held)
      held when cue.files == [file_name] -> place_cue_release(acquisition, cue, held)
      _one_track_of_several_files -> place_track(acquisition)
    end
  end

  defp place_by_itself(%Acquisition{} = acquisition) do
    case serial_place(acquisition) do
      {:taken, detail, held} ->
        succeed_at(acquisition, held, {:finding, "position_taken", detail})

      within ->
        succeed_unplaced(acquisition, within, fn -> place_alone_or_within(acquisition, within) end)
    end
  end

  defp place_alone_or_within(acquisition, within) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(automatic(title(acquisition)))

    categorize(work.id, acquisition)
    credit(acquisition, work.id, expression.id)
    position_within(within, work.id, manifestation.id)
    represent(acquisition, work.id, [expression])
    carry(acquisition, manifestation.id)
  end

  defp place_narration(acquisition) do
    tags = embedded_tags(acquisition)
    stated = Streams.first(tags, Registry.audiobook().titled_by)

    case stated || UntitledReading.of(acquisition) do
      %UntitledReading{} = reading ->
        book = reading.name || title(acquisition)

        acquisition
        |> narration_for(reading.key, book, reading)
        |> carry_part(acquisition, reading.sequence)

      _stated_or_in_no_folder ->
        book = stated || title(acquisition)

        acquisition
        |> narration_for("narration:" <> String.downcase(String.trim(book)), book, nil)
        |> carry_part(acquisition, Streams.number(tags, Registry.audiobook().sequenced_by))
    end
  end

  defp narration_for(acquisition, key, book, untitled) do
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(NarrationKey, [%{key: key, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(NarrationKey, :key, key)

    if inserted == 0 and live?(existing.narration_digital_item_id) and
         (untitled == nil or
            UntitledReading.lies_at?(untitled, existing.narration_digital_item_id)),
       do: %{
         manifestation_id: existing.narration_manifestation_id,
         digital_item_id: existing.narration_digital_item_id
       },
       else: moved_here_or_new(existing, acquisition, book, untitled)
  end

  defp moved_here_or_new(narration_key, acquisition, book, nil),
    do: create_narration(narration_key, acquisition, book)

  defp moved_here_or_new(narration_key, acquisition, book, untitled) do
    :ok = key_moved_away(narration_key, untitled)
    here = Enum.find(UntitledReading.lying_at(untitled), &live?(&1.digital_item_id))

    if here,
      do: keyed_by(narration_key, here),
      else: create_narration(narration_key, acquisition, book)
  end

  defp key_moved_away(%NarrationKey{narration_digital_item_id: nil}, _untitled), do: :ok

  defp key_moved_away(%NarrationKey{} = moved, untitled) do
    Repo.insert!(
      %NarrationKey{
        key: UntitledReading.key_once_moved(untitled, moved.narration_digital_item_id),
        narration_manifestation_id: moved.narration_manifestation_id,
        narration_digital_item_id: moved.narration_digital_item_id
      },
      on_conflict: :nothing
    )

    :ok
  end

  defp keyed_by(narration_key, narration) do
    narration_key
    |> Ecto.Changeset.change(
      narration_manifestation_id: narration.manifestation_id,
      narration_digital_item_id: narration.digital_item_id
    )
    |> Repo.update!()

    narration
  end

  defp create_narration(narration_key, acquisition, book) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(automatic(book))

    categorize(work.id, acquisition)
    credit(acquisition, work.id, expression.id)
    represent(acquisition, work.id, [expression])

    {:ok, %{digital_item: digital_item}} =
      Catalog.create_digital_item(manifestation.id, automatic(book))

    keyed_by(narration_key, %{
      manifestation_id: manifestation.id,
      digital_item_id: digital_item.id
    })
  end

  defp carry_part(narration, acquisition, numbered) do
    sequence =
      if numbered == nil or part_held?(narration.digital_item_id, numbered),
        do: next_part(narration.digital_item_id),
        else: numbered

    {:ok, %{asset: _asset}} =
      Catalog.create_asset(
        narration.digital_item_id,
        %{
          id: acquisition.id,
          location: acquisition.location,
          measurement: acquisition.measurement,
          part_sequence: sequence,
          essence: acquisition.essence,
          verification_interval_seconds: verification_interval(acquisition),
          roles: [%{role_class: :acquired, role: "original"}]
        },
        automatic(Path.basename(acquisition.inbox_path))
      )

    :ok = first_check(acquisition)
    record_probe(acquisition)

    acquisition |> Acquisition.placed_changeset(narration.digital_item_id) |> Repo.update!()

    record_chapters(acquisition, narration, sequence)
    restate_extent(narration)
    record_issue_date(acquisition, narration.manifestation_id)
    :ok = record_issuer(acquisition, narration.manifestation_id)
    record_analysis_source(narration.manifestation_id, narration.digital_item_id)

    {:ok, _event} =
      PlatformEvents.record("placed", {:res, narration.digital_item_id}, Actor.current())

    :placed
  end

  defp record_chapters(acquisition, narration, sequence) do
    offset = parts_before(narration, sequence)
    length = stated_duration_ms(acquisition.probe)
    reading = narration.manifestation_id

    Repo.update_all(
      from(a in Address,
        where: a.target_id == ^reading and a.selector_type == :temporal and a.start_ms >= ^offset
      ),
      inc: [start_ms: length, end_ms: length]
    )

    Repo.update_all(
      from(r in ResumePosition,
        where: r.res_id == ^reading and r.unit == :millisecond and r.position >= ^offset
      ),
      inc: [position: length]
    )

    Repo.update_all(
      from(q in PlayQueue,
        join: e in PlayQueueEntry,
        on: e.principal_id == q.principal_id and e.position == q.current_index,
        where: e.res_id == ^reading and q.position_ms >= ^offset
      ),
      inc: [position_ms: length]
    )

    for chapter <- Streams.chapters(acquisition.probe) do
      {:ok, %{address: address}} =
        Catalog.create_address(narration.manifestation_id, %{
          selector_type: :temporal,
          start_ms: chapter["start_ms"] + offset,
          end_ms: chapter["end_ms"] + offset
        })

      name_chapter(address.id, chapter["title"])
    end

    :ok
  end

  defp name_chapter(_address_id, nil), do: :ok

  defp name_chapter(address_id, title) do
    {:ok, _} =
      Catalog.create_nomen(%{
        res_id: address_id,
        nomen_string: title,
        provenance: :automatic
      })

    :ok
  end

  defp parts_before(narration, sequence) do
    Repo.all(
      from a in Acquisition,
        join: s in Asset,
        on: s.id == a.id,
        where: a.digital_item_id == ^narration.digital_item_id,
        where: s.part_sequence < ^sequence,
        select: a.probe
    )
    |> Enum.map(&stated_duration_ms/1)
    |> Enum.sum()
  end

  defp stated_duration_ms(probe) when is_map(probe) do
    case get_in(probe, ["format", "duration"]) do
      nil -> 0
      _stated -> Streams.duration_ms(probe)
    end
  end

  defp stated_duration_ms(_unprobed), do: 0

  defp part_held?(digital_item_id, sequence) do
    held =
      Repo.all(
        from a in Acquisition,
          join: s in Asset,
          on: s.id == a.id,
          where: s.digital_item_id == ^digital_item_id and s.part_sequence == ^sequence,
          where: a.state == :placed and is_nil(a.missing_since),
          select: s.id
      )

    MapSet.size(Lifecycle.live_among(held)) > 0
  end

  defp next_part(digital_item_id) do
    sequences = for asset <- Catalog.assets_of(digital_item_id), do: asset.part_sequence || 0

    Enum.max([0 | sequences]) + 1
  end

  defp restate_extent(narration) do
    probes =
      Repo.all(
        from a in Acquisition,
          where: a.digital_item_id == ^narration.digital_item_id,
          select: a.probe
      )

    stated = probes |> Enum.map(&stated_duration_ms/1) |> Enum.sum()

    record_measured(narration.manifestation_id, measured(:millisecond, stated))
  end

  defp record_measured(_manifestation_id, nil), do: :ok

  defp record_measured(manifestation_id, {unit, magnitude}) do
    {:ok, _} = Addressing.record_extent(manifestation_id, unit, magnitude)
    :ok
  end

  defp credit(acquisition, work_id, expression_id) do
    case Registry.credits_of_category(category_of(acquisition)) do
      nil ->
        :ok

      per_level ->
        tags = embedded_tags(acquisition)
        separator = separator(acquisition)

        for {level, roles} <- per_level, {role, tag_names} <- roles do
          Credits.record(
            subject(level, work_id, expression_id),
            role,
            Credits.named_by(tags, tag_names, separator)
          )
        end

        :ok
    end
  end

  defp separator(%Acquisition{probe: probe}) when is_map(probe),
    do: Registry.tag_separator(get_in(probe, ["format", "format_name"]))

  defp separator(%Acquisition{}), do: nil

  defp subject(:work, work_id, _expression_id), do: {:work, work_id}
  defp subject(:expression, _work_id, expression_id), do: {:expression, expression_id}

  defp position_within(nil, _work_id, _manifestation_id), do: :ok

  defp position_within(%{} = within, work_id, manifestation_id) do
    {:ok, _inspired} = Catalog.inspire(within.serial_work_id, work_id)

    {:ok, _part} =
      Catalog.add_manifestation_part(
        within.serial_manifestation_id,
        manifestation_id,
        within.position
      )

    :ok
  end

  defp serial_place(%Acquisition{} = acquisition) do
    case Registry.serial_of(category_of(acquisition)) do
      nil -> nil
      rule -> serial_place(acquisition, rule)
    end
  end

  defp serial_place(acquisition, rule) do
    tags = embedded_tags(acquisition)
    filed = filed_as(acquisition)

    case Streams.first(tags, rule.named_by) || show_above(acquisition) || filed[:serial_name] do
      nil ->
        nil

      name ->
        serial = serial_for(rule, name)
        position = arranged(rule, tags)

        case occupant(serial.serial_manifestation_id, position) do
          nil ->
            Map.put(serial, :position, position)

          held ->
            {:taken,
             %{serial_manifestation_id: serial.serial_manifestation_id, position: position}, held}
        end
    end
  end

  defp show_above(%Acquisition{root: nil}), do: nil

  defp show_above(%Acquisition{media_class: :video} = acquisition),
    do: Sidecar.show_above(Library.root!(acquisition.root), acquisition.inbox_path)

  defp show_above(%Acquisition{}), do: nil

  defp arranged(rule, tags) do
    within = Streams.number(tags, rule.numbered_by)

    case {Streams.number(tags, rule.seasoned_by), within} do
      {nil, _only_a_number} -> within
      {_season, nil} -> nil
      {season, episode} -> season * rule.episodes_per_season + episode
    end
  end

  defp occupant(_whole_manifestation_id, nil), do: nil

  defp occupant(whole_manifestation_id, position) do
    case Enum.find(Catalog.parts_of(whole_manifestation_id), &(&1.position == position)) do
      nil -> nil
      %{part_id: held} -> held
    end
  end

  defp serial_for(rule, name) do
    key = "#{rule.category}:#{String.downcase(String.trim(name))}"
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(SerialKey, [%{key: key, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(SerialKey, :key, key)

    if inserted == 0 and live?(existing.serial_manifestation_id),
      do: %{
        serial_work_id: existing.serial_work_id,
        serial_manifestation_id: existing.serial_manifestation_id
      },
      else: create_serial(existing, rule, name)
  end

  defp create_serial(serial_key, rule, name) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(automatic(name))

    {:ok, _} = Catalog.categorize(work.id, @category_scheme, rule.category, :automatic)

    serial_key
    |> Ecto.Changeset.change(
      serial_work_id: work.id,
      serial_manifestation_id: manifestation.id
    )
    |> Repo.update!()

    %{serial_work_id: work.id, serial_manifestation_id: manifestation.id}
  end

  defp represent(acquisition, work_id, expressions) do
    case derivable(acquisition, Representative.significant(work_id)) do
      empty when map_size(empty) == 0 ->
        :ok

      attributes ->
        for expression <- expressions do
          {:ok, _described} = Representative.describe(expression.id, attributes)
        end

        Representative.promote(work_id)
        :ok
    end
  end

  defp derivable(acquisition, significant) do
    %{}
    |> shape(acquisition, significant)
    |> turn(acquisition, significant)
  end

  defp shape(derived, acquisition, significant) do
    with true <- "aspect_ratio" in significant,
         {width, height} <- Streams.dimensions(acquisition.probe) do
      Map.put(derived, "aspect_ratio", Geometry.ratio(width, height))
    else
      _absent -> derived
    end
  end

  defp turn(derived, acquisition, significant) do
    with true <- "orientation" in significant,
         turn when not is_nil(turn) <- read_turn(acquisition) do
      Map.put(derived, "orientation", turn)
    else
      _absent -> derived
    end
  end

  defp read_turn(acquisition) do
    acquisition.location
    |> Storage.leading(Orientation.head_bytes())
    |> Orientation.of()
  end

  defp carry(acquisition, manifestation_id) do
    {:ok, %{digital_item: digital_item}} =
      Catalog.create_digital_item(manifestation_id, automatic(title(acquisition)))

    create_original(acquisition, digital_item.id)
    record_probe(acquisition)
    record_extent(acquisition, manifestation_id)
    record_issue_date(acquisition, manifestation_id)
    record_analysis_source(manifestation_id, digital_item.id)

    acquisition |> Acquisition.placed_changeset(digital_item.id) |> Repo.update!()

    {:ok, _event} = PlatformEvents.record("placed", {:res, digital_item.id}, Actor.current())

    :placed
  end

  defp create_original(acquisition, digital_item_id) do
    {:ok, %{asset: _asset}} =
      Catalog.create_asset(
        digital_item_id,
        %{
          id: acquisition.id,
          location: acquisition.location,
          measurement: acquisition.measurement,
          essence: acquisition.essence,
          verification_interval_seconds: verification_interval(acquisition),
          roles: [%{role_class: :acquired, role: "original"}]
        },
        automatic(Path.basename(acquisition.inbox_path))
      )

    first_check(acquisition)
  end

  defp first_check(%Acquisition{root: nil}), do: :ok
  defp first_check(%Acquisition{digest: nil}), do: :ok

  defp first_check(%Acquisition{id: id, inserted_at: read_at}) do
    {:ok, _recorded} = Assets.record_verification(id, :verified, read_at)
    :ok
  end

  defp succeed_at(acquisition, held_manifestation_id, taken) do
    case lost_item(held_manifestation_id) do
      nil -> taken
      digital_item_id -> take_over(acquisition, digital_item_id)
    end
  end

  defp succeed_unplaced(%Acquisition{root: root} = acquisition, within, place)
       when is_binary(root) and (is_nil(within) or is_nil(within.position)) do
    case same_companion(acquisition) || alone_in_directory(acquisition) do
      nil -> place.()
      digital_item_id -> take_over(acquisition, digital_item_id)
    end
  end

  defp succeed_unplaced(_acquisition, _within, place), do: place.()

  defp lost_item(manifestation_id) do
    carriers =
      Repo.all(
        from a in Acquisition,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          where: d.manifestation_id == ^manifestation_id and a.state == :placed,
          order_by: d.id,
          select: {d.id, a.root, a.missing_since}
      )

    live = Lifecycle.live_among(Enum.map(carriers, &elem(&1, 0)))
    carriers = Enum.filter(carriers, &MapSet.member?(live, elem(&1, 0)))

    if carriers != [] and
         Enum.all?(carriers, fn {_item, root, missing} -> root != nil and missing != nil end),
       do: carriers |> hd() |> elem(0)
  end

  defp lost_item_of(digital_item_id) do
    manifestation = Repo.get!(DigitalItem, digital_item_id).manifestation_id
    if lost_item(manifestation) == digital_item_id, do: digital_item_id
  end

  defp place_as_before(%Acquisition{root: nil}), do: nil

  defp place_as_before(%Acquisition{} = acquisition) do
    with digital_item_id when is_binary(digital_item_id) <- item_of_same_file(acquisition),
         true <- live?(digital_item_id) do
      take_over(acquisition, digital_item_id)
    else
      _none_or_recycled -> nil
    end
  end

  defp item_of_same_file(%Acquisition{root: root, inbox_path: path, size: size, sample: sample}) do
    still_carried =
      from a in Acquisition,
        where: a.state == :placed and is_nil(a.missing_since),
        select: a.digital_item_id

    Repo.one(
      from a in Acquisition,
        where: a.root == ^root and a.inbox_path == ^path and a.state == :placed,
        where: a.size == ^size and a.sample == ^sample and not is_nil(a.missing_since),
        where: a.digital_item_id not in subquery(still_carried),
        order_by: [desc: a.id],
        limit: 1,
        select: a.digital_item_id
    )
  end

  defp same_companion(%Acquisition{media_class: :companion} = acquisition) do
    from(a in Acquisition,
      where: a.root == ^acquisition.root and a.inbox_path == ^acquisition.inbox_path,
      where: a.media_class == :companion and a.companion_kind == ^acquisition.companion_kind,
      where: a.state == :placed and a.id != ^acquisition.id,
      order_by: a.id,
      select: a.digital_item_id
    )
    |> Repo.all()
    |> Enum.find_value(&lost_item_of/1)
  end

  defp same_companion(%Acquisition{}), do: nil

  defp alone_in_directory(acquisition) do
    from(a in Acquisition,
      where: a.root == ^acquisition.root and a.inbox_directory == ^acquisition.inbox_directory,
      where: a.media_class == ^acquisition.media_class,
      where: a.state in [:placed, :superseded] and a.id != ^acquisition.id,
      distinct: true,
      select: a.digital_item_id
    )
    |> Repo.all()
    |> case do
      [only] -> lost_item_of(only)
      _none_or_several -> nil
    end
  end

  defp take_over(acquisition, digital_item_id) do
    item = Repo.get!(DigitalItem, digital_item_id)
    now = DateTime.utc_now()

    for lost <-
          Repo.all(
            from a in Acquisition, where: a.digital_item_id == ^item.id and a.state == :placed
          ) do
      :ok = Assets.recycle_gone_original(lost.id, Actor.current(), now)
      lost |> Acquisition.superseded_changeset(now) |> Repo.update!()

      for finding <-
            Repo.all(
              from f in Finding,
                where: f.acquisition_id == ^lost.id and f.kind == "library_file_removed",
                where: is_nil(f.cleared_at)
            ) do
        {:ok, _cleared} = Ingest.clear_finding(finding.id, Actor.current(), now)
      end

      :ok = PlayThrough.forget(lost.id, Actor.current())
    end

    create_original(acquisition, item.id)
    record_probe(acquisition)
    record_extent(acquisition, item.manifestation_id)
    record_issue_date(acquisition, item.manifestation_id)
    readdress(acquisition, item.manifestation_id)

    acquisition |> Acquisition.placed_changeset(item.id) |> Repo.update!()

    {:ok, _event} = PlatformEvents.record("placed", {:res, item.id}, Actor.current())

    :placed
  end

  defp readdress(%Acquisition{media_class: :video} = acquisition, manifestation_id) do
    wanted =
      acquisition.streams
      |> Enum.filter(& &1["content"])
      |> Streams.track_selectors()

    addressed = Enum.filter(Catalog.addresses_of(manifestation_id), &(&1.selector_type == :track))
    live = Lifecycle.live_among(Enum.map(addressed, & &1.id))
    held = for a <- addressed, MapSet.member?(live, a.id), into: %{}, do: {selector(a), a}

    for {selector, address} <- held, selector not in wanted do
      {:ok, _recycling} = Lifecycle.recycle(address.id, Actor.current())
    end

    for selector <- wanted, not Map.has_key?(held, selector) do
      {:ok, _} = Catalog.create_address(manifestation_id, selector)
    end

    :ok
  end

  defp readdress(%Acquisition{}, _manifestation_id), do: :ok

  defp selector(address) do
    Map.take(address, [
      :selector_type,
      :stream_kind,
      :stream_language,
      :stream_disposition,
      :stream_channels,
      :stream_ordinal
    ])
  end

  defp record_probe(%Acquisition{probe: nil}), do: :states_none

  defp record_probe(acquisition), do: Probe.record(acquisition.id, acquisition.probe)

  defp record_extent(acquisition, manifestation_id) do
    case extent_of(acquisition) do
      nil ->
        :ok

      {unit, magnitude} ->
        {:ok, _} = Addressing.record_extent(manifestation_id, unit, magnitude)
        :ok
    end
  end

  defp record_issue_date(acquisition, manifestation_id) do
    case issued_date(acquisition) do
      nil -> :ok
      date -> relate(manifestation_id, Repo.get!(TimeSpanKey, date).time_span_id)
    end
  end

  @doc "Records the date a placed holding's container states."
  @spec record_date(Acquisition.t()) :: :recorded | :states_none
  def record_date(%Acquisition{state: :placed} = acquisition) do
    Actor.as(Principals.system!().id, fn ->
      case issued_date(acquisition) do
        nil ->
          :states_none

        date ->
          manifestation = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

          relate(manifestation, time_span_for(date))

          :recorded
      end
    end)
  end

  @doc "Records a placed holding's probe against the asset whose bytes it read."
  @spec record_probe!(Acquisition.t()) :: :recorded | :recorded_already | :states_none
  def record_probe!(%Acquisition{state: :placed} = acquisition) do
    Actor.as(Principals.system!().id, fn ->
      case Annotations.current_derivation("ffprobe", acquisition.id) do
        nil -> record_probe(acquisition)
        _already -> :recorded_already
      end
    end)
  end

  @doc "Records how much of a placed holding there is, from the probe already on the acquisition."
  @spec record_extent(Acquisition.t()) :: :recorded | :measured_already | :states_none
  def record_extent(%Acquisition{state: :placed} = acquisition) do
    Actor.as(Principals.system!().id, fn ->
      manifestation = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

      case extent_of(acquisition) do
        nil -> :states_none
        {unit, magnitude} -> measure(manifestation, unit, magnitude)
      end
    end)
  end

  defp measure(manifestation_id, unit, magnitude) do
    case Addressing.get_extent(manifestation_id, unit) do
      nil ->
        {:ok, _} = Addressing.record_extent(manifestation_id, unit, magnitude)
        :recorded

      _already ->
        :measured_already
    end
  end

  @doc "The date a holding's container states it was issued, or nil where it states none."
  @spec issued_date(Acquisition.t()) :: String.t() | nil
  def issued_date(acquisition),
    do: Streams.date(embedded_tags(acquisition), Registry.issued_by())

  defp relate(manifestation_id, time_span_id) do
    refinement = Refinements.name!("time-of-publication-or-manufacture")

    unless time_span_id in Catalog.associated(manifestation_id, refinement) do
      {:ok, _} = Catalog.associate(manifestation_id, time_span_id, refinement, :automatic)
    end

    :ok
  end

  @doc "The time-span a date as stated names: joined where one holds the date, created where none does."
  @spec time_span_for(String.t()) :: Ecto.UUID.t()
  def time_span_for(date) do
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(TimeSpanKey, [%{key: date, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(TimeSpanKey, :key, date)

    if inserted == 0 and live?(existing.time_span_id),
      do: existing.time_span_id,
      else: create_time_span(existing, date)
  end

  defp create_time_span(time_span_key, date) do
    {:ok, %{res: res}} = Catalog.create_named_res(:time_span, automatic(date))

    time_span_key |> Ecto.Changeset.change(time_span_id: res.id) |> Repo.update!()

    res.id
  end

  @doc "Places a holding as a companion."
  @spec recognize_companion(Acquisition.t()) ::
          :recognized | :already | :not_a_companion | :corrected | :purged
  def recognize_companion(%Acquisition{state: :placed} = acquisition) do
    case Lifecycle.state(acquisition.digital_item_id) do
      {:purged, _res, _tombstone} -> :purged
      _live_or_recycled -> recognized(acquisition)
    end
  end

  defp recognized(acquisition) do
    kind =
      Registry.companion_kind(
        Path.basename(acquisition.inbox_path),
        fn -> Storage.leading_file(Storage.path(acquisition.location), 4096) end
      )

    cond do
      acquisition.companion_kind != nil -> :already
      kind == nil -> :not_a_companion
      true -> unless_corrected(acquisition, Catalog.work_of(acquisition.digital_item_id), kind)
    end
  end

  defp unless_corrected(acquisition, work, kind) do
    corrected? =
      Repo.exists?(
        from c in Pluteus.Catalog.Category,
          where: c.res_id == ^work and c.scheme == @category_scheme,
          where: c.provenance == :local
      )

    if corrected? do
      :corrected
    else
      :ok = Actor.as(Principals.system!().id, fn -> as_companion(acquisition, work, kind) end)
      link_companions(acquisition.root, acquisition.inbox_directory)
      :recognized
    end
  end

  defp as_companion(acquisition, work, kind) do
    category = Registry.companion_category(kind)

    {:ok, :ok} =
      Repo.transaction(fn ->
        acquisition
        |> Ecto.Changeset.change(
          companion_kind: kind,
          media_class: :companion,
          category: category
        )
        |> Repo.update!()

        {1, _} =
          Repo.update_all(
            from(c in Pluteus.Catalog.Category,
              where: c.res_id == ^work and c.scheme == @category_scheme,
              where: c.provenance == :automatic
            ),
            set: [value: category, updated_at: DateTime.utc_now()]
          )

        :ok
      end)

    :ok
  end

  @doc "Records the label and the carrier a placed holding's container states, on the release or reading it is part of."
  @spec record_issue(Acquisition.t()) :: :recorded | :states_none | :not_released | :purged
  def record_issue(%Acquisition{state: :placed} = acquisition) do
    case Lifecycle.state(acquisition.digital_item_id) do
      {:purged, _res, _tombstone} ->
        :purged

      _live_or_recycled ->
        Actor.as(Principals.system!().id, fn -> issue_of_held(acquisition) end)
    end
  end

  defp issue_of_held(acquisition) do
    carried = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

    case on_a_release(carried) do
      {release, medium} ->
        recorded_issue(acquisition, release, medium)

      nil ->
        if a_reading?(carried), do: recorded_reading(acquisition, carried), else: :not_released
    end
  end

  defp a_reading?(carried) do
    Repo.exists?(from k in NarrationKey, where: k.narration_manifestation_id == ^carried)
  end

  defp recorded_reading(acquisition, reading) do
    name = issuer(acquisition)
    if name, do: issuer_for(name)

    :ok = record_issuer(acquisition, reading)

    if name, do: :recorded, else: :states_none
  end

  defp recorded_issue(acquisition, release, medium) do
    name = issuer(acquisition)
    if name, do: issuer_for(name)

    :ok = record_issuer(acquisition, release)
    :ok = record_carrier(acquisition, medium)

    stated = [name, Streams.first(embedded_tags(acquisition), Registry.carriers_stated_by())]
    if Enum.any?(stated), do: :recorded, else: :states_none
  end

  defp on_a_release(carried) do
    case Catalog.wholes_of(carried) do
      [%{whole_id: medium}] ->
        case Catalog.wholes_of(medium) do
          [%{whole_id: release}] -> {release, medium}
          [] -> nil
        end

      [] ->
        case Catalog.parts_of(carried) do
          [%{part_id: medium} | _more] -> released_whole(carried, medium)
          [] -> nil
        end
    end
  end

  defp released_whole(carried, medium) do
    if Catalog.parts_of(medium) != [], do: {carried, medium}
  end

  @doc "The label or publisher a holding's container names as having issued it, or nil."
  @spec issuer(Acquisition.t()) :: String.t() | nil
  def issuer(acquisition) do
    case Streams.first(embedded_tags(acquisition), Registry.issuers()) do
      nil -> nil
      name -> name |> String.trim() |> String.normalize(:nfc) |> blank_to_nil()
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(name), do: name

  @doc "The collective agent an issuer's name names, joined where one holds it and created where none does."
  @spec issuer_for(String.t(), :automatic | :local) :: Ecto.UUID.t()
  def issuer_for(name, provenance \\ :automatic) do
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(IssuerKey, [%{key: name, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(IssuerKey, :key, name)

    if inserted == 0 and live?(existing.issuer_id),
      do: existing.issuer_id,
      else: create_issuer(existing, name, provenance)
  end

  defp create_issuer(issuer_key, name, provenance) do
    {:ok, %{res: res}} =
      Catalog.create_named_res(:collective_agent, %{nomen_string: name, provenance: provenance})

    issuer_key |> Ecto.Changeset.change(issuer_id: res.id) |> Repo.update!()

    res.id
  end

  defp record_issuer(acquisition, manifestation_id) do
    case issuer(acquisition) do
      nil -> :ok
      name -> issued_by(manifestation_id, Repo.get!(IssuerKey, name).issuer_id)
    end
  end

  defp issued_by(manifestation_id, issuer_id) do
    refinement = Refinements.name!("issued-by")

    unless issuer_id in Catalog.associated(manifestation_id, refinement) do
      {:ok, _} = Catalog.associate(manifestation_id, issuer_id, refinement, :automatic)
    end

    :ok
  end

  defp record_carrier(acquisition, medium_id) do
    scheme = Registry.carrier_scheme()

    with stated when is_binary(stated) <-
           Streams.first(embedded_tags(acquisition), Registry.carriers_stated_by()),
         carrier when carrier != "" <- String.trim(stated),
         nil <- Catalog.category_of(medium_id, scheme) do
      {:ok, _} = Catalog.categorize(medium_id, scheme, carrier, :automatic)
    end

    :ok
  end

  defp extent_of(%Acquisition{media_class: class, probe: probe})
       when class in [:audio, :video] and is_map(probe) do
    case get_in(probe, ["format", "duration"]) do
      nil -> nil
      _stated -> measured(:millisecond, Streams.duration_ms(probe))
    end
  end

  defp extent_of(%Acquisition{media_class: :package} = acquisition) do
    {:ok, %{content: content}} = Container.read(acquisition.location)

    measured(:page, length(content))
  end

  defp extent_of(%Acquisition{}), do: nil

  defp measured(_unit, magnitude) when magnitude <= 0, do: nil
  defp measured(unit, magnitude), do: {unit, magnitude}

  defp record_analysis_source(manifestation_id, digital_item_id) do
    now = DateTime.utc_now()

    Repo.insert_all(
      "analysis_sources",
      [
        %{
          manifestation_id: Ecto.UUID.dump!(manifestation_id),
          digital_item_id: Ecto.UUID.dump!(digital_item_id),
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: :manifestation_id
    )

    :ok
  end

  defp place_track(acquisition) do
    tags = embedded_tags(acquisition)

    case release_key(acquisition, tags) do
      {:conflict, identifiers} ->
        {:finding, "evidence_names_two_releases", %{identifiers: identifiers}}

      {:ok, key} ->
        place_track_keyed(acquisition, tags, key)
    end
  end

  defp place_track_keyed(acquisition, tags, key) do
    release = release_for(key, release_name(acquisition, tags), tags, separator(acquisition))

    disc = Streams.number(tags, ["disc", "discnumber"]) || 1
    position = Streams.number(tags, ["track", "tracknumber"])
    medium = medium_for(release, disc, release_name(acquisition, tags))

    case occupant(medium, position) do
      nil ->
        succeed_unplaced(acquisition, %{position: position}, fn ->
          place_track_in(acquisition, release, medium, position)
        end)

      held ->
        succeed_at(
          acquisition,
          held,
          {:finding, "position_taken", %{disc: disc, track: position, release_key: key}}
        )
    end
  end

  defp place_track_in(acquisition, release, medium, position) do
    {:ok, %{work: work, expression: recording, manifestation: track}} =
      Catalog.create_work(automatic(title(acquisition)))

    categorize(work.id, acquisition)

    Credits.record(
      {:work, work.id},
      :artist,
      Credits.from_tags(embedded_tags(acquisition), :artist, separator(acquisition))
    )

    {:ok, _} = Catalog.add_manifestation_part(medium, track.id, position)
    {:ok, _} = Catalog.aggregate(release.expression_id, recording.id)
    :ok = record_issuer(acquisition, release.manifestation_id)
    :ok = record_carrier(acquisition, medium)
    carry(acquisition, track.id)
  end

  @doc "The key a track's release is grouped by, from the track's own evidence."
  @spec release_key(Acquisition.t(), map()) :: {:ok, String.t()} | {:conflict, [String.t()]}
  def release_key(acquisition, tags) do
    album = tags["album"]
    album_artist = Streams.first(tags, ["album_artist", "albumartist", "album artist"])

    case Streams.release_identifiers(tags) do
      [identifier] ->
        {:ok, "musicbrainz:" <> identifier}

      [_, _ | _] = identifiers ->
        {:conflict, identifiers}

      [] when is_binary(album) and is_binary(album_artist) ->
        evidence = [album, album_artist, tags["date"], Streams.disc_total(tags)]
        {:ok, "tags:" <> Jason.encode!(evidence)}

      [] when is_binary(album) and acquisition.inbox_directory != "." ->
        evidence = [acquisition.root, acquisition.inbox_directory, album]
        {:ok, "folder:" <> Jason.encode!(evidence)}

      [] ->
        {:ok, alone(acquisition)}
    end
  end

  defp alone(acquisition), do: "single:" <> acquisition.id

  @doc "Moves a track on a release of its own into the release its evidence names."
  @spec regroup(Acquisition.t()) :: :became | :joined | :unchanged | :position_taken
  def regroup(%Acquisition{state: :placed, media_class: :audio} = acquisition) do
    tags = embedded_tags(acquisition)
    alone = alone(acquisition)

    with {:ok, key} when key != alone <- release_key(acquisition, tags),
         %ReleaseKey{} = own <- Repo.get(ReleaseKey, alone),
         %{} = place <- only_track(acquisition, own) do
      Actor.as(Principals.system!().id, fn -> regroup(acquisition, tags, key, own, place) end)
    else
      _stays -> :unchanged
    end
  end

  defp regroup(acquisition, tags, key, own, place) do
    case release_holding(key) do
      nil ->
        {1, _} =
          Repo.update_all(from(k in ReleaseKey, where: k.key == ^own.key),
            set: [key: key, updated_at: DateTime.utc_now()]
          )

        :became

      release ->
        medium = medium_for(release, place.disc, release_name(acquisition, tags))

        if occupant(medium, place.position) do
          :position_taken
        else
          move(own, place, release, medium)
          :ok = record_carrier(acquisition, medium)
          :joined
        end
    end
  end

  defp only_track(acquisition, own) do
    with %DigitalItem{manifestation_id: track} <-
           Repo.get(DigitalItem, acquisition.digital_item_id),
         true <- live?(track) and live?(own.release_manifestation_id),
         [%{whole_id: medium, position: position}] <- Catalog.wholes_of(track),
         [%{whole_id: release, position: disc}] when release == own.release_manifestation_id <-
           Catalog.wholes_of(medium),
         [_track] <- Catalog.parts_of(medium),
         [_medium] <- Catalog.parts_of(release) do
      %{track: track, medium: medium, position: position, disc: disc}
    else
      _elsewhere -> nil
    end
  end

  defp release_holding(key) do
    case Repo.one(from k in ReleaseKey, where: k.key == ^key, lock: "FOR UPDATE") do
      nil ->
        nil

      held ->
        if live?(held.release_manifestation_id) do
          %{
            manifestation_id: held.release_manifestation_id,
            expression_id: held.release_expression_id
          }
        else
          Repo.delete!(held)
          nil
        end
    end
  end

  defp move(own, place, release, medium) do
    {1, _} =
      Repo.delete_all(
        from p in ManifestationPart,
          where: p.whole_id == ^place.medium and p.part_id == ^place.track
      )

    {:ok, _} = Catalog.add_manifestation_part(medium, place.track, place.position)

    reselect(own.release_expression_id, release.expression_id)
    reassociate(own.release_manifestation_id, release.manifestation_id)

    %Expression{work_id: work_id} = Repo.get!(Expression, own.release_expression_id)
    {:ok, _} = Lifecycle.recycle(work_id, Principals.system!().id)
  end

  defp reselect(from, to) do
    moving = selected_by(from)
    Repo.delete_all(from a in Aggregation, where: a.aggregating_expression_id == ^from)

    for recording <- moving -- selected_by(to),
        do: {:ok, _} = Catalog.aggregate(to, recording)
  end

  defp selected_by(expression_id) do
    Repo.all(
      from a in Aggregation,
        where: a.aggregating_expression_id == ^expression_id,
        select: a.aggregated_expression_id
    )
  end

  defp reassociate(from, to) do
    now = DateTime.utc_now()

    for {end_moved, other_end} <- [subject_id: :object_id, object_id: :subject_id] do
      held =
        from h in Association,
          where: field(h, ^end_moved) == ^to,
          where: h.refinement == parent_as(:moving).refinement,
          where: field(h, ^other_end) == field(parent_as(:moving), ^other_end)

      moving =
        from a in Association, as: :moving, where: field(a, ^end_moved) == ^from

      Repo.delete_all(from a in moving, where: exists(held))
      Repo.update_all(moving, set: [{end_moved, to}, updated_at: now])
    end
  end

  defp release_for(key, name, tags, separator) do
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(ReleaseKey, [%{key: key, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(ReleaseKey, :key, key)

    if inserted == 0 and live?(existing.release_manifestation_id),
      do: %{
        manifestation_id: existing.release_manifestation_id,
        expression_id: existing.release_expression_id
      },
      else: create_release(existing, name, tags, separator)
  end

  defp live?(nil), do: false
  defp live?(res_id), do: match?({:live, _}, Lifecycle.state(res_id))

  defp create_release(release_key, name, tags, separator) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(automatic(name))

    Credits.record(
      {:work, work.id},
      :album_artist,
      Credits.from_tags(tags, :album_artist, separator)
    )

    {:ok, _} =
      Catalog.categorize(
        work.id,
        @category_scheme,
        Registry.release_category(),
        :automatic
      )

    release_key
    |> Ecto.Changeset.change(
      release_manifestation_id: manifestation.id,
      release_expression_id: expression.id
    )
    |> Repo.update!()

    %{manifestation_id: manifestation.id, expression_id: expression.id}
  end

  defp medium_for(release, disc, name) do
    case Enum.find(Catalog.parts_of(release.manifestation_id), &(&1.position == disc)) do
      %{part_id: medium} ->
        medium

      nil ->
        {:ok, %{manifestation: medium}} =
          Catalog.add_manifestation(release.expression_id, automatic("#{name}, disc #{disc}"))

        {:ok, _} = Catalog.add_manifestation_part(release.manifestation_id, medium.id, disc)
        medium.id
    end
  end

  defp release_name(acquisition, tags), do: tags["album"] || title(acquisition)

  @doc "The cue sheet beside a file that names it in a FILE line, or nil where none does."
  @spec cue_sheet_for(Acquisition.t()) :: Cue.t() | nil
  def cue_sheet_for(acquisition) do
    file_name = cue_file_name(acquisition)

    from(a in Acquisition,
      where: a.inbox_directory == ^acquisition.inbox_directory,
      where: a.companion_kind == "cue_sheet",
      where: a.state in [:identified, :placed]
    )
    |> in_root(acquisition.root)
    |> Repo.all()
    |> Enum.map(&Cue.parse(Storage.read(&1.location)))
    |> Enum.find(&(file_name in &1.files))
  end

  defp cue_file_name(acquisition),
    do: acquisition.inbox_path |> Path.basename() |> String.normalize(:nfc)

  defp place_cue_release(acquisition, cue, held) do
    duration_ms = Streams.duration_ms(acquisition.probe)

    extents =
      held
      |> Enum.with_index()
      |> Enum.map(fn {cue_track, index} ->
        {cue_track, Enum.at(held, index + 1, %{start_ms: duration_ms}).start_ms}
      end)

    case Enum.find(extents, fn {cue_track, finish} -> finish <= cue_track.start_ms end) do
      nil ->
        place_cue_tracks(acquisition, cue, extents)

      {cue_track, finish} ->
        {:finding, "cue_track_without_length",
         %{track: cue_track.number, start_ms: cue_track.start_ms, end_ms: finish}}
    end
  end

  defp place_cue_tracks(acquisition, cue, extents) do
    tags = embedded_tags(acquisition)
    name = cue.title || release_name(acquisition, tags)

    release =
      release_for(alone(acquisition), name, tags, separator(acquisition))

    medium = medium_for(release, 1, name)

    Enum.each(extents, fn {cue_track, finish} ->
      place_cue_track(release, medium, cue_track, finish)
    end)

    :ok = record_issuer(acquisition, release.manifestation_id)
    :ok = record_carrier(acquisition, medium)
    carry(acquisition, release.manifestation_id)
  end

  defp place_cue_track(release, medium, cue_track, finish) do
    {:ok, %{work: work, expression: recording, manifestation: track}} =
      Catalog.create_work(automatic(cue_track.title || "Track #{cue_track.number}"))

    {:ok, _} =
      Catalog.categorize(
        work.id,
        @category_scheme,
        Registry.track_category(),
        :automatic
      )

    {:ok, _} = Catalog.add_manifestation_part(medium, track.id, cue_track.number)
    {:ok, _} = Catalog.aggregate(release.expression_id, recording.id)

    {:ok, %{address: extent}} =
      Catalog.create_address(release.manifestation_id, %{
        selector_type: :temporal,
        start_ms: cue_track.start_ms,
        end_ms: finish
      })

    {:ok, _} = Catalog.associate(extent.id, track.id, "extent-of", :automatic)

    {:ok, _} = Addressing.record_extent(track.id, :millisecond, finish - cue_track.start_ms)
  end

  defp place_container(acquisition) do
    case serial_place(acquisition) do
      {:taken, detail, held} ->
        succeed_at(acquisition, held, {:finding, "position_taken", detail})

      within ->
        succeed_unplaced(acquisition, within, fn -> place_container(acquisition, within) end)
    end
  end

  defp place_container(acquisition, within) do
    name = title(acquisition)
    content = Enum.filter(acquisition.streams, & &1["content"])
    {commentary, main} = Enum.split_with(content, &("comment" in &1["disposition"]))

    languages =
      main
      |> Enum.filter(&(&1["kind"] in ["audio", "subtitle"]))
      |> Enum.map(& &1["language"])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(
        automatic(name),
        automatic(expression_name(name, List.first(languages)))
      )

    categorize(work.id, acquisition)
    position_within(within, work.id, manifestation.id)
    offer_file_name_number(acquisition, within)

    parallel =
      for language <- Enum.drop(languages, 1) do
        {:ok, %{expression: parallel}} =
          Catalog.add_expression_embodied_in(
            work.id,
            manifestation.id,
            automatic(expression_name(name, language))
          )

        parallel
      end

    represent(acquisition, work.id, [expression | parallel])

    for stream <- commentary do
      {:ok, _} =
        Catalog.create_work_embodied_in(
          manifestation.id,
          automatic(commentary_name(name)),
          automatic(expression_name(commentary_name(name), stream["language"]))
        )
    end

    for selector <- Streams.track_selectors(content) do
      {:ok, _} = Catalog.create_address(manifestation.id, selector)
    end

    carry(acquisition, manifestation.id)
  end

  defp expression_name(name, nil), do: name
  defp expression_name(name, language), do: "#{name} (#{language})"

  defp commentary_name(name), do: "#{name}, commentary"

  @numbered_by_name "numbered_only_by_file_name"

  defp offer_file_name_number(acquisition, %{position: nil}) do
    offer_number(
      acquisition,
      Registry.serial_of(category_of(acquisition)),
      Registry.file_name_number(Path.basename(acquisition.inbox_path))
    )
  end

  defp offer_file_name_number(_acquisition, _within), do: :ok

  defp offer_number(_acquisition, %{episodes_per_season: nil}, _marker), do: :ok
  defp offer_number(_acquisition, _rule, nil), do: :ok

  defp offer_number(acquisition, rule, %{"season" => season, "episode" => episode}) do
    season = String.to_integer(season)
    episode = String.to_integer(episode)

    if episode < rule.episodes_per_season and season * rule.episodes_per_season + episode > 0,
      do: record_finding_once(acquisition, @numbered_by_name, %{season: season, episode: episode})

    :ok
  end

  @doc "Numbers an episode at the season and episode its file name carries, for the person asking."
  @spec number_from_file_name(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, pos_integer()} | {:error, :position_taken}
  def number_from_file_name(finding_id, principal_id) do
    %Finding{kind: @numbered_by_name, cleared_at: nil, detail: detail} =
      finding = Repo.get!(Finding, finding_id)

    acquisition = Repo.get!(Acquisition, finding.acquisition_id)
    manifestation_id = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
    [%ManifestationPart{whole_id: serial}] = Catalog.wholes_of(manifestation_id)
    %{episodes_per_season: per_season} = Registry.serial_of(category_of(acquisition))
    position = detail["season"] * per_season + detail["episode"]

    Actor.as(principal_id, fn ->
      case occupant(serial, position) do
        nil ->
          {1, _} =
            Repo.update_all(
              from(p in ManifestationPart,
                where: p.whole_id == ^serial and p.part_id == ^manifestation_id,
                where: is_nil(p.position)
              ),
              set: [position: position, updated_at: DateTime.utc_now()]
            )

          {:ok, _cleared} = Ingest.clear_finding(finding.id, principal_id)
          {:ok, position}

        _held ->
          {:error, :position_taken}
      end
    end)
  end

  @doc "Takes the language off the names placement gave a container's works and its manifestation."
  @spec retitle(Acquisition.t()) :: :retitled | :unchanged | :purged
  def retitle(%Acquisition{state: :placed, media_class: :video} = acquisition) do
    case Repo.get(DigitalItem, acquisition.digital_item_id) do
      nil -> :purged
      item -> Actor.as(Principals.system!().id, fn -> retitle(acquisition, item) end)
    end
  end

  defp retitle(acquisition, %DigitalItem{manifestation_id: manifestation_id}) do
    works = manifestation_id |> Catalog.expressions_in() |> Enum.map(& &1.work_id)

    wrong =
      for %{"language" => language} when is_binary(language) <- acquisition.streams,
          name <- [title(acquisition), commentary_name(title(acquisition))],
          into: %{},
          do: {expression_name(name, language), name}

    named =
      Repo.all(
        from n in Nomen,
          where: n.res_id in ^[manifestation_id | works],
          where: n.provenance == :automatic and n.nomen_string in ^Map.keys(wrong)
      )

    for nomen <- named,
        do:
          nomen
          |> Ecto.Changeset.change(nomen_string: wrong[nomen.nomen_string])
          |> Repo.update!()

    if named == [], do: :unchanged, else: :retitled
  end

  @doc "Records tags as what the documents beside a file state, and corrects what placement read from them."
  @spec restate(Acquisition.t(), map()) :: :unchanged | :restated | :purged
  def restate(%Acquisition{container_tags: tags}, tags), do: :unchanged

  def restate(%Acquisition{state: :identified} = acquisition, tags) do
    Actor.as(Principals.system!().id, fn ->
      acquisition |> Ecto.Changeset.change(container_tags: tags) |> Repo.update!()

      for finding <-
            Repo.all(
              from f in Finding,
                where: f.acquisition_id == ^acquisition.id and f.stage == :place,
                where: is_nil(f.cleared_at)
            ),
          do: {:ok, _} = Ingest.clear_finding(finding.id, Principals.system!().id)

      :restated
    end)
  end

  def restate(%Acquisition{state: :placed} = acquisition, tags) do
    case Repo.get(DigitalItem, acquisition.digital_item_id) do
      nil ->
        :purged

      item ->
        restated = %{acquisition | container_tags: tags}
        :ok = same_readings!(acquisition, restated)

        Actor.as(Principals.system!().id, fn ->
          :ok = rename(acquisition, title(acquisition), title(restated), item)
          :ok = redate(item.manifestation_id, issued_date(acquisition), issued_date(restated))
          acquisition |> Ecto.Changeset.change(container_tags: tags) |> Repo.update!()
          :restated
        end)
    end
  end

  defp same_readings!(was, now) do
    case Enum.reject(Map.keys(readings(was)), &(readings(was)[&1] == readings(now)[&1])) do
      [] ->
        :ok

      changed ->
        raise ArgumentError,
              "#{was.inbox_path} would be placed differently in #{Enum.join(changed, ", ")}, " <>
                "which restating its evidence does not correct"
    end
  end

  defp readings(acquisition) do
    tags = embedded_tags(acquisition)
    category = acquisition.category
    separator = separator(acquisition)

    Map.merge(
      %{
        serial: serial_reading(category, tags),
        credits: credit_reading(category, tags, separator)
      },
      audio_readings(acquisition, category, tags, separator)
    )
  end

  defp audio_readings(%Acquisition{media_class: :audio} = acquisition, "audiobook", tags, _sep),
    do: %{book: Streams.first(tags, Registry.audiobook().titled_by), issuer: issuer(acquisition)}

  defp audio_readings(%Acquisition{media_class: :audio}, "podcast_episode", _tags, _sep), do: %{}

  defp audio_readings(%Acquisition{media_class: :audio} = acquisition, _track, tags, separator) do
    %{
      release: release_key(acquisition, tags),
      artists: Credits.from_tags(tags, :artist, separator),
      issuer: issuer(acquisition),
      carrier: Streams.first(tags, Registry.carriers_stated_by())
    }
  end

  defp audio_readings(%Acquisition{}, _category, _tags, _separator), do: %{}

  defp serial_reading(category, tags) when is_binary(category) do
    case Registry.serial_of(category) do
      nil -> nil
      rule -> {Streams.first(tags, rule.named_by), arranged(rule, tags)}
    end
  end

  defp serial_reading(nil, _tags), do: nil

  defp credit_reading(category, tags, separator) when is_binary(category) do
    for {_level, roles} <- Registry.credits_of_category(category) || [],
        {role, names} <- roles,
        do: {role, Credits.named_by(tags, names, separator)}
  end

  defp credit_reading(nil, _tags, _separator), do: []

  defp rename(_acquisition, same, same, _item), do: :ok

  defp rename(acquisition, was, now, %DigitalItem{manifestation_id: manifestation_id}) do
    expressions = Catalog.expressions_in(manifestation_id)

    languages = [nil | for(%{"language" => language} <- acquisition.streams, do: language)]

    renamed =
      for language <- Enum.uniq(languages),
          {from, to} <- [{was, now}, {commentary_name(was), commentary_name(now)}],
          into: %{},
          do: {expression_name(from, language), expression_name(to, language)}

    Repo.all(
      from n in Nomen,
        where:
          n.res_id in ^[
            manifestation_id
            | Enum.map(expressions, & &1.id) ++ Enum.map(expressions, & &1.work_id)
          ],
        where: n.provenance == :automatic and n.nomen_string in ^Map.keys(renamed)
    )
    |> Enum.each(fn nomen ->
      nomen |> Ecto.Changeset.change(nomen_string: renamed[nomen.nomen_string]) |> Repo.update!()
    end)
  end

  defp redate(_manifestation_id, same, same), do: :ok

  defp redate(manifestation_id, was, now) do
    if was do
      %TimeSpanKey{time_span_id: span} = Repo.get!(TimeSpanKey, was)

      Repo.delete_all(
        from a in Association,
          where: a.subject_id == ^manifestation_id and a.object_id == ^span,
          where: a.refinement == ^Refinements.name!("time-of-publication-or-manufacture"),
          where: a.provenance == :automatic
      )
    end

    if now, do: relate(manifestation_id, time_span_for(now)), else: :ok
  end

  @doc "Links every placed companion in a directory to what it describes."
  @spec link_companions(String.t() | nil, String.t()) :: :ok
  def link_companions(root, directory) do
    if unplaced_in?(root, directory) do
      :ok
    else
      {companions, media} =
        root
        |> placed_in(directory)
        |> Enum.reject(&SaidCover.said?/1)
        |> Enum.split_with(&(&1.media_class == :companion))

      Actor.as(Principals.system!().id, fn ->
        Enum.each(companions, &link_companion(&1, media))
      end)

      :ok
    end
  end

  @extra_of_several "extra_of_several"

  @doc "The association refinement linking an extra to its film or series."
  @spec extra_link() :: String.t()
  def extra_link, do: Refinements.name!("extra-of")

  @doc "Links every placed extra a directory's files bear on to its film or series."
  @spec link_extras(String.t() | nil, String.t()) :: :ok
  def link_extras(root, directory) do
    root
    |> unlinked_extras(directory)
    |> Enum.group_by(&Map.get(filed_as(&1), :extra_of, []))
    |> Enum.each(fn {directories, extras} ->
      belongs_to = extra_belongs_to(root, directories)
      Actor.as(Principals.system!().id, fn -> Enum.each(extras, &link_extra(&1, belongs_to)) end)
    end)
  end

  @doc "Links every placed extra of a library root whose film or series is known by now."
  @spec link_waiting_extras(String.t()) :: :ok
  def link_waiting_extras(root) do
    waiting =
      root
      |> every_unlinked_extra()
      |> Repo.all()
      |> Enum.group_by(&Map.get(filed_as(&1), :extra_of, []))

    for {directories, extras} <- waiting,
        {:ok, _object} = belongs_to <- [extra_belongs_to(root, directories)] do
      Actor.as(Principals.system!().id, fn -> Enum.each(extras, &link_extra(&1, belongs_to)) end)
    end

    :ok
  end

  defp link_extra(_extra, :none), do: :ok

  defp link_extra(extra, {:ambiguous, several}),
    do: record_finding_once(extra, @extra_of_several, %{releases: several})

  defp link_extra(extra, {:ok, object}) do
    {:ok, _} = Catalog.associate(manifestation_of(extra), object, extra_link(), :automatic)
    clear_findings(extra, @extra_of_several)
  end

  defp unlinked_extras(root, directory) do
    outermost = directory |> Path.split() |> hd()

    from(a in every_unlinked_extra(root),
      where: fragment("split_part(?, '/', 1)", a.inbox_directory) == ^outermost
    )
    |> Repo.all()
  end

  defp every_unlinked_extra(root) do
    from(a in Acquisition,
      join: d in DigitalItem,
      on: d.id == a.digital_item_id,
      left_join: l in Association,
      on: l.subject_id == d.manifestation_id and l.refinement == ^extra_link(),
      where: a.state == :placed and a.category == ^Registry.extra_category(),
      where: is_nil(l.subject_id),
      where: is_nil(a.inbox_released_at) or is_nil(a.root),
      order_by: a.id
    )
    |> in_root(root)
  end

  defp extra_belongs_to(_root, []), do: :none

  defp extra_belongs_to(root, [directory | wider]) do
    main = main_videos(root, directory)

    cond do
      Enum.any?(main, &(&1.state != :placed)) -> :none
      main == [] -> extra_belongs_to(root, wider)
      true -> describes_release(main)
    end
  end

  defp main_videos(root, directory) do
    from(a in Acquisition,
      left_join: f in Finding,
      on: f.acquisition_id == a.id and is_nil(f.cleared_at) and a.state != :placed,
      left_join: d in DigitalItem,
      on: d.id == a.digital_item_id,
      where: is_nil(f.id) and (a.state != :placed or not is_nil(d.id)),
      where: a.media_class == :video and a.category != ^Registry.extra_category(),
      where: a.state in [:identified, :placed],
      where:
        a.inbox_directory == ^directory or
          fragment("starts_with(?, ?)", a.inbox_directory, ^(directory <> "/")),
      where: is_nil(a.inbox_released_at) or is_nil(a.root),
      order_by: a.id
    )
    |> in_root(root)
    |> Repo.all()
  end

  defp unplaced_in?(root, directory) do
    from(a in Acquisition,
      left_join: f in Finding,
      on: f.acquisition_id == a.id and f.stage in [:identify, :place] and is_nil(f.cleared_at),
      where: a.inbox_directory == ^directory,
      where: is_nil(a.inbox_released_at) or is_nil(a.root),
      where: a.state in [:recorded, :stored, :identified] and is_nil(f.id)
    )
    |> in_root(root)
    |> Repo.exists?()
  end

  defp placed_in(root, directory) do
    from(a in Acquisition,
      where: a.inbox_directory == ^directory and a.state == :placed,
      where: is_nil(a.inbox_released_at) or is_nil(a.root),
      order_by: a.id
    )
    |> in_root(root)
    |> Repo.all()
  end

  defp in_root(query, nil), do: from(a in query, where: is_nil(a.root))
  defp in_root(query, root), do: from(a in query, where: a.root == ^root)

  defp link_companion(companion, media) do
    subject = manifestation_of(companion)
    refinement = companion_link(companion.companion_kind)

    unless Catalog.associated(subject, refinement) != [] do
      case described_by(companion, media) do
        {:ok, object} ->
          {:ok, _} = Catalog.associate(subject, object, refinement, :automatic)
          clear_findings(companion, "companion_describes_several_releases")

        :none ->
          :ok

        {:ambiguous, releases} ->
          record_finding_once(companion, "companion_describes_several_releases", %{
            releases: releases
          })
      end
    end
  end

  defp link_said_covers(acquisition) do
    covers =
      if SaidCover.said?(acquisition),
        do: [Repo.get!(Acquisition, acquisition.id)],
        else: SaidCover.awaiting(acquisition)

    Enum.each(covers, &link_said_cover/1)
    :placed
  end

  defp link_said_cover(cover) do
    case SaidCover.describes(cover) do
      {:ok, held} ->
        subject = manifestation_of(cover)
        refinement = companion_link(SaidCover.kind())

        for object <- held,
            do: {:ok, _} = Catalog.associate(subject, object, refinement, :automatic)

        clear_findings(cover, "companion_describes_several_releases")

      {:error, {:several_holdings, releases}} ->
        record_finding_once(cover, "companion_describes_several_releases", %{releases: releases})

      {:error, _nothing_without_a_cover} ->
        :ok
    end
  end

  defp described_by(%Acquisition{companion_kind: "lyrics"} = lyrics, media),
    do: named_after(lyrics, media)

  defp described_by(%Acquisition{companion_kind: kind} = companion, media)
       when kind in ["metadata", "subtitles"] do
    case named_after(companion, media) do
      :none -> describes_release(media)
      found -> found
    end
  end

  defp described_by(_companion, media), do: describes_release(media)

  defp named_after(companion, media) do
    base = base_name(companion.inbox_path)

    case Enum.find(media, &(base_name(&1.inbox_path) == base)) do
      nil -> named_under(base, media)
      holding -> {:ok, manifestation_of(holding)}
    end
  end

  defp named_under(base, media) do
    media
    |> Enum.filter(&String.starts_with?(base, base_name(&1.inbox_path) <> "."))
    |> Enum.max_by(&String.length(base_name(&1.inbox_path)), fn -> nil end)
    |> case do
      nil -> :none
      holding -> {:ok, manifestation_of(holding)}
    end
  end

  defp describes_release(media) do
    case media |> Enum.map(&(&1 |> manifestation_of() |> release_of())) |> Enum.uniq() do
      [] -> :none
      [release] -> {:ok, release}
      releases -> {:ambiguous, releases}
    end
  end

  @doc "The release a manifestation is part of, or itself where it is part of none."
  @spec release_of(Ecto.UUID.t()) :: Ecto.UUID.t()
  def release_of(manifestation_id) do
    case Catalog.wholes_of(manifestation_id) do
      [] -> manifestation_id
      [%{whole_id: whole} | _] -> release_of(whole)
    end
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

  @doc "The name a file shares with the files named after it."
  @spec base_name(String.t()) :: String.t()
  def base_name(inbox_path),
    do: inbox_path |> Path.basename() |> Path.rootname() |> String.normalize(:nfc)

  defp categorize(work_id, %Acquisition{said_kind: said} = acquisition) do
    provenance = if said, do: :local, else: :automatic
    {:ok, _} = Catalog.categorize(work_id, @category_scheme, category_of(acquisition), provenance)
  end

  defp category_of(%Acquisition{category: category}) when is_binary(category), do: category

  defp filed_as(%Acquisition{} = acquisition),
    do:
      Registry.path_evidence(acquisition.root, acquisition.inbox_path, acquisition.media_class) ||
        %{}

  @doc "The tags a holding carries, where the file's own container wins over its documents."
  @spec embedded_tags(Acquisition.t()) :: map()
  def embedded_tags(%Acquisition{} = acquisition),
    do: Map.merge(acquisition.container_tags, Streams.tags(acquisition.probe))

  defp title(acquisition) do
    Streams.first(embedded_tags(acquisition), ["title"]) ||
      stem_or_file_name(acquisition.inbox_path)
  end

  defp stem_or_file_name(inbox_path) do
    case base_name(inbox_path) do
      "" -> inbox_path |> Path.basename() |> String.normalize(:nfc)
      stem -> stem
    end
  end

  defp automatic(name), do: %{nomen_string: name, provenance: :automatic}

  defp verification_interval(%Acquisition{root: nil, media_class: media_class}) do
    :pluteus
    |> Application.fetch_env!(Ingest)
    |> Keyword.fetch!(:verification_interval_seconds)
    |> Map.fetch!(media_class)
  end

  defp verification_interval(%Acquisition{root: root}),
    do: Library.root!(root).verification_interval_seconds

  defp record_finding(acquisition, kind, detail) do
    Ingest.record_finding(%{
      stage: :place,
      kind: kind,
      permanent: true,
      detail: detail,
      acquisition_id: acquisition.id
    })

    :finding
  end

  defp record_finding_once(acquisition, kind, detail) do
    unless Repo.exists?(open_findings(acquisition, kind)),
      do: record_finding(acquisition, kind, detail)
  end

  defp clear_findings(acquisition, kind) do
    for finding <- Repo.all(open_findings(acquisition, kind)),
        do: {:ok, _} = Ingest.clear_finding(finding.id, Principals.system!().id)

    :ok
  end

  defp open_findings(acquisition, kind) do
    from f in Finding,
      where: f.acquisition_id == ^acquisition.id and f.kind == ^kind and is_nil(f.cleared_at)
  end
end
