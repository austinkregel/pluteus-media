defmodule Pluteus.Ingest.Place do
  @moduledoc """
  Places an identified acquisition in the catalog (spec-04 §6).

  A holding's work, expression, manifestation, digital item and asset are
  written in one transaction, with the asset taking the acquisition's
  identifier, and the same transaction records the placement on the
  acquisition. Every catalog write is the deployment's own and is attributed to
  the System principal.

  Every name and category placement writes carries automatic provenance, so a
  member's correction outranks it. Placement never renames anything it did not
  just create: a track joining a release adds nothing to the release's names.

  Placement acts on evidence and does not guess. Where the evidence is
  contradictory or a position is already taken, it records a finding and leaves
  the acquisition unplaced for a person.

  A position held by a holding whose library file is gone is not taken: the new file
  is that holding's copy, and so is a file with no position alone where a lost one was
  (spec-04 §4.9).
  """

  import Ecto.Query, only: [from: 2]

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
  alias Pluteus.Ingest.SerialKey
  alias Pluteus.Ingest.Streams
  alias Pluteus.Ingest.TimeSpanKey
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.PlatformEvents
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Orientation
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage

  @category_scheme "work-category"

  @doc """
  The scheme placement records work categories in.
  """
  @spec category_scheme() :: String.t()
  def category_scheme, do: @category_scheme

  @doc """
  The association refinement linking a companion of a kind to what it
  describes.

  A companion kind names its own relation — a cover art file is the cover art of
  what it depicts — so the refinement is the kind said as a relation rather than a
  second vocabulary beside it. The name is asserted against the registry (spec-01
  §6.3), so a kind the registry carries no refinement for raises rather than
  reaching `Pluteus.Catalog.associate/3` with a name it will refuse.
  """
  @spec companion_link(String.t()) :: String.t()
  def companion_link(kind) do
    Refinements.name!(String.replace(kind, "_", "-") <> "-of")
  end

  @doc """
  One pass of the place stage: every identified acquisition with no uncleared
  finding at this stage whose directory has settled, in the order they were
  acquired.

  Every such acquisition, deployment-wide. The inbox is read to answer whether an
  inbox directory has settled and narrows nothing else, because
  `Pluteus.Ingest.inbox/0` is the only one there is. Given a directory it does not
  hold, the inbox has nothing waiting in it, so the acquisitions from that directory
  are settled and are placed.

  An acquisition adopted in a library root is settled against its root (spec-04
  §4.7), and is placed only while the root is mounted. One whose root is not is left
  for a later pass; everything else is placed first, and the pass then raises naming
  each such root, so a share that is late fails the job loudly without holding back
  the inbox or another root.
  """
  @spec place_due(Path.t()) :: [{Ecto.UUID.t(), term()}]
  def place_due(inbox) do
    blocked =
      from f in Finding,
        where: f.stage == :place and is_nil(f.cleared_at),
        select: f.acquisition_id

    due =
      Repo.all(
        from a in Acquisition,
          where: a.state == :identified,
          where: a.id not in subquery(blocked),
          order_by: a.id
      )

    unmounted =
      for name <- due |> Enum.map(& &1.root) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
          root = Library.root!(name),
          not Library.mounted?(root),
          do: root

    outcomes =
      due
      |> Enum.reject(&(&1.root in Enum.map(unmounted, fn root -> root.name end)))
      |> Enum.filter(&settled?(inbox, &1))
      |> Enum.map(fn acquisition ->
        {acquisition.id,
         Ingest.isolated(:place, %{acquisition_id: acquisition.id}, fn -> place(acquisition) end)}
      end)

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    outcomes
  end

  defp settled?(inbox, %Acquisition{root: nil, inbox_directory: directory}),
    do: directory_settled?(inbox, directory)

  defp settled?(_inbox, %Acquisition{root: name, inbox_directory: directory}),
    do: library_directory_settled?(Library.root!(name), directory)

  @doc """
  Whether nothing in a directory of a library root is still arriving: no file there
  waits to be adopted, and no acquisition from it waits to be identified.

  Every file in a root stays there, so a file waits only until it is adopted; one
  adopted and not yet decided is a finding (§6.3), and does not hold back the files
  beside it.
  """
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
        names
        |> Enum.map(&if(directory == ".", do: &1, else: Path.join(directory, &1)))
        |> Enum.filter(
          &(match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(root.path, &1))) and
              not Registry.ignored?(&1))
        )
        |> Enum.any?(&(not adopted?(root, &1)))

      {:error, :enoent} ->
        false
    end
  end

  defp adopted?(root, relative) do
    Repo.exists?(
      from a in Acquisition,
        where: a.root == ^root.name and a.inbox_path == ^relative,
        where: is_nil(a.inbox_released_at)
    )
  end

  @doc """
  Whether nothing in an inbox directory is still arriving: no file there waits
  to be acquired, and no acquisition from it waits to be identified.

  A file the deployment looked at and could not say the category of is not waiting; it is
  a finding, and it stays in the inbox until a person answers it (§6.3). One such file
  must not stop everything beside it from being placed, which is why it is excluded here
  and not merely skipped.
  """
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

  # A file still in the inbox because nothing says what it is has been looked at already.
  # It waits for a person, not for the deployment.
  defp answered?(relative) do
    Repo.exists?(
      from a in Acquisition,
        join: f in Finding,
        on: f.acquisition_id == a.id and f.stage == :examine and is_nil(f.cleared_at),
        where: is_nil(a.root) and a.inbox_path == ^relative
    )
  end

  @doc """
  Places one identified acquisition. Placing one already placed changes
  nothing.
  """
  @spec place(Acquisition.t()) :: :placed | :finding | :already_placed
  def place(%Acquisition{state: :placed}), do: :already_placed

  # The bytes are read before the transaction opens, since reading a large file
  # takes as long as the file is large, and a transaction is not held open for
  # it. They must still be the bytes that were identified.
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

        case place_by_class(acquisition) do
          :placed -> :placed
          {:finding, kind, detail} -> record_finding(acquisition, kind, detail)
        end
      end)

    link_companions(acquisition.root, acquisition.inbox_directory)
    outcome
  end

  # A file taken from the inbox is in primary storage and read again here. A file in a
  # library root is the one adoption measured where it still has the size and
  # modification time recorded, which `Pluteus.Catalog.measure_in_place/2` checks.
  defp measured(%Acquisition{root: nil, location: location}), do: Catalog.measure(location)

  defp measured(%Acquisition{location: location} = acquisition),
    do:
      Catalog.measure_in_place(
        location,
        Map.take(acquisition, [:size, :mtime, :digest, :digest_algorithm])
      )

  # Two placements running at once contend for the same few rows: the probe's tool
  # version, a grouping key, an artist key. Each waits for the other to commit, which is
  # what makes one release out of two tracks, and two that took them in different orders
  # would deadlock instead of queueing.
  #
  # The order every placement keeps is: the tool version, then the time-span key for the
  # date its container states, then the issuer key for the label or publisher it names, then its
  # one grouping key — a release, a serial or a narration — then the artist keys its
  # credits name. `locked!/3` holds a placement to it, taking the key's lock on the read,
  # since an insert that conflicts locks nothing and the row may already be there.
  #
  # The three that do not depend on the catalog are taken here, before anything is written.
  # The tool version comes first because a placement of a file carrying no streams would
  # otherwise never take it at all. The time-span key is second, and it has to be here
  # rather than where the date is recorded: a date is shared by every holding issued then,
  # so it is as contended as an artist is, and taking it after the artist keys put the two
  # in both orders across concurrent placements. That deadlocked.
  #
  # It is the whole transaction's order rather than one placement's. Several placements
  # inside one transaction hold what each of them took, so a later one asking for a row
  # in a different order than an earlier one is the same cycle.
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

  # A grouping key, held for the rest of the transaction. The row is there either way: this
  # runs after an insert that either made it or found it.
  defp locked!(schema, field, key) do
    Repo.one!(from k in schema, where: field(k, ^field) == ^key, lock: "FOR UPDATE")
  end

  # §6.9. Two of the categories an audio holding can take are not tracks of a release. A
  # narration is a rendering of a text, so the text is the work and the reading is an
  # expression of it; a podcast episode is a work of its own within its serial. Anything
  # else was published as a track, which is what §6.4 places.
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

  # Whether placement will put this acquisition on a holding an issuer is recorded for: a
  # release, whose label issued it, or a reading, whose publisher did (the issuers
  # registry). An episode is a work of its own within its serial and is issued by nobody
  # its tags name. The audio branch above, answered without placing.
  defp issued?(%Acquisition{media_class: :audio} = acquisition),
    do: category_of(acquisition) != "podcast_episode"

  defp issued?(%Acquisition{}), do: false

  defp place_released(acquisition) do
    case cue_sheet_for(acquisition) do
      nil -> place_track(acquisition)
      cue -> place_cue_release(acquisition, cue)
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

  # --- Audiobooks (§6.9) ------------------------------------------------------------

  # §6.9. A narration is a new rendering of the same material, so the work is the text and
  # the reading is an expression of it. The author is credited on the work and the narrator
  # on the expression, and the edition as published is the manifestation.
  #
  # The work is named by the book rather than by the file, because a file of a reading in
  # several parts is named for the chapter it holds and the work is the whole text.
  #
  # Several files are parts of one digital item: nothing was released as a track, so a
  # second file joins the reading the first made rather than becoming a holding beside it.
  defp place_narration(acquisition) do
    tags = embedded_tags(acquisition)
    book = Streams.first(tags, Registry.audiobook().titled_by) || title(acquisition)

    acquisition
    |> narration_for(book)
    |> carry_part(acquisition, tags)
  end

  # Joins the reading holding the key, or creates it, as `release_for/3` joins a release.
  defp narration_for(acquisition, book) do
    key = "narration:" <> String.downcase(String.trim(book))
    now = DateTime.utc_now()

    {inserted, _} =
      Repo.insert_all(NarrationKey, [%{key: key, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :key
      )

    existing = locked!(NarrationKey, :key, key)

    if inserted == 0 and live?(existing.narration_digital_item_id),
      do: %{
        manifestation_id: existing.narration_manifestation_id,
        digital_item_id: existing.narration_digital_item_id
      },
      else: create_narration(existing, acquisition, book)
  end

  defp create_narration(narration_key, acquisition, book) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(automatic(book))

    categorize(work.id, acquisition)
    credit(acquisition, work.id, expression.id)
    represent(acquisition, work.id, [expression])

    {:ok, %{digital_item: digital_item}} =
      Catalog.create_digital_item(manifestation.id, automatic(book))

    narration_key
    |> Ecto.Changeset.change(
      narration_manifestation_id: manifestation.id,
      narration_digital_item_id: digital_item.id
    )
    |> Repo.update!()

    %{manifestation_id: manifestation.id, digital_item_id: digital_item.id}
  end

  # One part of a reading: an asset of the reading's digital item, at the sequence the file
  # states. A file stating none is placed after those that do, in arrival order, because a
  # reading has an order whether or not its files say so.
  defp carry_part(narration, acquisition, tags) do
    sequence =
      Streams.number(tags, Registry.audiobook().sequenced_by) ||
        next_part(narration.digital_item_id)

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

    # The part belongs to the reading before the reading is measured, because the sum is
    # taken over the parts the digital item holds and this is one of them.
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

  # §6.9. A chapter is a region of the reading rather than a holding of its own, so it is
  # a temporal address on the manifestation and nothing more: no work, no manifestation,
  # no digital item. The container states it, which is why nothing is derived here and a
  # container stating none produces none.
  #
  # A chapter's own times are relative to the file that declares them, and the address is
  # against the whole reading, so each is shifted past the parts that come before it. A
  # chapter at nought in part two is an hour into the reading, and recording it at nought
  # would put it in part one.
  #
  # Files reach the inbox in no order the reading promises, so a part may arrive after one
  # that follows it. That later part was offset past the parts placed before it and not
  # past this one, so every region of the reading from where this part begins is moved on
  # by this part's length before this part's own are recorded — and so is every place a
  # person stopped in it, or the next resume would land this part's length short of
  # where they were.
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

  # A chapter the container titles is named by it. One it does not is a region with no name
  # of its own, which §6.3's composed name answers rather than a number invented here.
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

  # How much reading comes before a part: the stated duration of every part the reading
  # holds at a lower sequence. An asset carries the sequence and the acquisition carries
  # the probe that states the duration, and the two share an identifier.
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

  defp next_part(digital_item_id) do
    sequences = for asset <- Catalog.assets_of(digital_item_id), do: asset.part_sequence || 0

    Enum.max([0 | sequences]) + 1
  end

  # §8.4. A reading's extent is the whole reading, so it is the sum of its parts and is
  # restated as each one joins. Recording one part's length as the whole's would make every
  # position a surface computes against it wrong.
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

  # Who the holding credits, per the level the registry names. A category the registry
  # names nobody for credits nobody, which is every category but the two §6.9 reaches.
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

  # Several names in one tag are separated the way the container separates them, so the
  # probe's own format name is what decides it (§6.4).
  defp separator(%Acquisition{probe: probe}) when is_map(probe),
    do: Registry.tag_separator(get_in(probe, ["format", "format_name"]))

  defp separator(%Acquisition{}), do: nil

  defp subject(:work, work_id, _expression_id), do: {:work, work_id}
  defp subject(:expression, _work_id, expression_id), do: {:expression, expression_id}

  # --- Serials (§6.9, spec-01 §5.4) -------------------------------------------------

  # §5.4 puts the two halves of a serial at different levels, and criterion 39 turns on
  # the second: the issue's work is connected to the serial's work by inspiration, and
  # where the issue sits is carried between their manifestations. The serial work has no
  # part, so nothing here writes one.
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

  # The serial is resolved before the issue's work exists, so that an issue whose number
  # the series already holds is a finding rather than a refused write part way through
  # placing it, which is how §6.4 answers the same collision between two tracks.
  defp serial_place(%Acquisition{} = acquisition) do
    case Registry.serial_of(category_of(acquisition)) do
      nil -> nil
      rule -> serial_place(acquisition, rule)
    end
  end

  # The serial is named by the container where the container names one, and by the path
  # where it does not: a rip states nothing about the show it is an episode of, and the
  # directory it was filed under is the household saying so.
  defp serial_place(acquisition, rule) do
    tags = embedded_tags(acquisition)
    filed = filed_as(acquisition)

    case Streams.first(tags, rule.named_by) || filed[:serial_name] do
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

  # Where an issue sits in its serial, as the one integer spec-01 §12.1 arranges by.
  #
  # A serial numbered within seasons states two figures and is arranged by one, so the
  # season is the registry's stride and the episode is within it. Both have to be stated:
  # a bare number is not a season and an episode, and composing one from a figure nobody
  # said was a pair would order a series by something it never said.
  defp arranged(rule, tags) do
    within = Streams.number(tags, rule.numbered_by)

    case {Streams.number(tags, rule.seasoned_by), within} do
      {nil, _only_a_number} -> within
      {_season, nil} -> nil
      {season, episode} -> season * rule.episodes_per_season + episode
    end
  end

  # The manifestation at a position within a whole: a track on its medium, an issue in its
  # serial. An issue the series does not number collides with nothing: a serial is ordered
  # where it says it is, and two issues stating no number are two parts of it all the same.
  defp occupant(_whole_manifestation_id, nil), do: nil

  defp occupant(whole_manifestation_id, position) do
    case Enum.find(Catalog.parts_of(whole_manifestation_id), &(&1.position == position)) do
      nil -> nil
      %{part_id: held} -> held
    end
  end

  # Joins the serial holding the key, or creates it, the way `release_for/3` joins a
  # release. A key whose serial has since been recycled or purged no longer groups
  # anything, and a new serial takes it over.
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

  # spec-01 §6.5. What the bytes already read supply of the attributes this work's type
  # names, recorded on each expression and promoted to the work where it has one in one
  # manifestation. Categorization runs first, because the type is what says which attributes
  # are significant and a work with no category admits none.
  #
  # A key, a medium of performance and an intended audience are not in the bytes, so a
  # musical or textual work derives nothing here and §6.5 leaves those to be authored.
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

  # --- A holding's carrier ------------------------------------------------------

  # The digital item carrying a manifestation, its asset, the probe's reading of
  # it, the manifestation's analysis source, and the placement on the record.
  defp carry(acquisition, manifestation_id) do
    {:ok, %{digital_item: digital_item}} =
      Catalog.create_digital_item(manifestation_id, automatic(title(acquisition)))

    create_original(acquisition, digital_item.id)
    record_probe(acquisition)
    record_extent(acquisition, manifestation_id)
    record_issue_date(acquisition, manifestation_id)
    record_analysis_source(manifestation_id, digital_item.id)

    acquisition |> Acquisition.placed_changeset(digital_item.id) |> Repo.update!()

    # spec-01 §11.2's platform class: what happened to the holdings, which every
    # member sees. Recorded against the transaction's own principal, which is the
    # System principal for everything this module does (§3).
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

  # [spec-03] §5.3: adoption read every byte of a library file where it lies to take the
  # digest the asset now records, and `Catalog.measure_in_place/2` took that digest only
  # because the file still has the size and modification time it had then. That read is
  # the asset's first check, dated when adoption recorded the file. A file from the inbox
  # was measured after it was moved into storage, and is checked on the schedule.
  defp first_check(%Acquisition{root: nil}), do: :ok

  defp first_check(%Acquisition{id: id, inserted_at: read_at}) do
    {:ok, _recorded} = Assets.record_verification(id, :verified, read_at)
    :ok
  end

  # --- A holding whose file is gone ([spec-04] §4.9) ----------------------------------

  # A position already held: by a holding whose file a library root no longer holds, the
  # new file is that holding's copy; by one that has its file, the position is taken.
  defp succeed_at(acquisition, held_manifestation_id, taken) do
    case lost_item(held_manifestation_id) do
      nil -> taken
      digital_item_id -> take_over(acquisition, digital_item_id)
    end
  end

  # A holding placement gives no position, adopted in a library root, is the copy of a
  # lost holding where the path says so: a companion of the same kind at the path the
  # lost companion's file was at, or a holding alone in the directory its lost file was
  # found in. A free position is a new holding.
  defp succeed_unplaced(%Acquisition{root: root} = acquisition, within, place)
       when is_binary(root) and (is_nil(within) or is_nil(within.position)) do
    case same_companion(acquisition) || alone_in_directory(acquisition) do
      nil -> place.()
      digital_item_id -> take_over(acquisition, digital_item_id)
    end
  end

  defp succeed_unplaced(_acquisition, _within, place), do: place.()

  # The digital item carrying a manifestation, where every placed file carrying the
  # manifestation is a library file no longer at its path, or nil. A holding with one
  # copy present still has its file, and an inbox file is in primary storage once taken.
  # Of two lost copies of one manifestation, the earlier is the holding's.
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

  # Every holding of the broad class ever placed from the directory, superseded ones with
  # the holding they were placed as: exactly one, and that one lost.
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

  # The new file realizes the holding's digital item in the place of the files that are
  # gone. What the bytes say is read from the new ones: the probe, the extent, the
  # streams' addresses, and analysis, which the new master makes due again. What placement
  # made above the digital item is the catalog's, and stays.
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

  # §6.5: a container's streams are addressed by what they are, so the addresses follow
  # the bytes. One naming a stream the new file does not carry is recycled, with what was
  # derived over it; a stream the holding has no address for is given one.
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

  # §6.1. The probe's input is the asset whose bytes it read, which is the res
  # spec-02 §4.1 requires a derivation name. A digital item realized by parts has
  # an asset per part under one manifestation, and a probe recorded against the
  # manifestation would make each part's reading supersede the last.
  #
  # The asset takes the acquisition's identifier (§6.1), so the acquisition's own
  # identifier is the asset's.
  defp record_probe(%Acquisition{probe: nil}), do: :states_none

  defp record_probe(acquisition), do: Probe.record(acquisition.id, acquisition.probe)

  # spec-01 §8.4. How much of the holding there is, in the unit its medium is
  # measured along. Every normalized position is a fraction of this figure, and
  # [spec-10] §13.2 weighs a reported position against it, so a holding without one
  # can carry an address but cannot say where in the whole that address sits.
  #
  # It goes on the manifestation, which is where the bytes are. An expression
  # embodied by two manifestations has two lengths, so the figure is not the
  # expression's to hold.
  defp record_extent(acquisition, manifestation_id) do
    case extent_of(acquisition) do
      nil ->
        :ok

      {unit, magnitude} ->
        {:ok, _} = Addressing.record_extent(manifestation_id, unit, magnitude)
        :ok
    end
  end

  # spec-01 §6.3's refinement of LRM-R35: when the edition in hand was issued, as the
  # container itself states it. It goes on the manifestation because it is a property of
  # the edition and not of the work — a reissue and a first pressing are one work and two
  # dates — and on the manifestation this holding is carried by, which is the one the
  # container is stating a date for.
  #
  # A container stating no date, or stating one in a form whose field order the form
  # itself does not fix, relates to no time-span. The date is then genuinely unexamined
  # rather than wrong, and [spec-10] §5.2 is what says so on a surface. Nothing here
  # consults the file's own timestamp, which spec-04 §4.5 forbids as evidence: it records
  # when the bytes were last written and a copy resets it.
  # The span itself was established before anything was written, where the order
  # placements keep puts it, so this reads the one that is already there.
  defp record_issue_date(acquisition, manifestation_id) do
    case issued_date(acquisition) do
      nil -> :ok
      date -> relate(manifestation_id, Repo.get!(TimeSpanKey, date).time_span_id)
    end
  end

  @doc """
  Records the date a placed holding's container states, for a holding placed before
  anything read one.

  The same reading, taken afterwards: the same tags, the same time-span and the same
  relation placement would have written. A holding whose container states no date it can
  read is left alone, because there is nothing to record and a file's own timestamp is
  not evidence of when anything was issued.
  """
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

  @doc """
  Records a placed holding's probe against the asset whose bytes it read, for one placed
  before that is where it went.

  §6.1 makes the probe's input the asset, which is what a surface asks about: a reading
  recorded against the manifestation is a true reading that nothing looks at, so a
  holding placed before this reserves §20's assumed shape for its category rather than
  its own. One already recorded is left as it is, so this can be run after any ingest.
  """
  @spec record_probe!(Acquisition.t()) :: :recorded | :recorded_already | :states_none
  def record_probe!(%Acquisition{state: :placed} = acquisition) do
    Actor.as(Principals.system!().id, fn ->
      case Annotations.current_derivation("ffprobe", acquisition.id) do
        nil -> record_probe(acquisition)
        _already -> :recorded_already
      end
    end)
  end

  @doc """
  Records how much of a placed holding there is, for one placed before anything measured
  it: the probe already on the acquisition, read the way placement reads it.

  A holding whose probe states no duration is left alone, and one already measured is
  left as it is, so this can be run after any ingest.
  """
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

  @doc """
  The date a holding's container states it was issued, or nil where it states none.
  """
  @spec issued_date(Acquisition.t()) :: String.t() | nil
  def issued_date(acquisition),
    do: Streams.date(embedded_tags(acquisition), Registry.issued_by())

  # A reading in several parts is one manifestation carrying an asset per part, so every
  # part states the same date about the same res and the relation is already there by the
  # second. The relation is the same fact however many files state it, so it is recorded
  # where it is absent rather than written again and refused.
  defp relate(manifestation_id, time_span_id) do
    refinement = Refinements.name!("time-of-publication-or-manufacture")

    unless time_span_id in Catalog.associated(manifestation_id, refinement) do
      {:ok, _} = Catalog.associate(manifestation_id, time_span_id, refinement, :automatic)
    end

    :ok
  end

  @doc """
  The time-span a date as stated names, joined where one holds it and created where none
  does, and held for the rest of the transaction so two writers stating one date queue on
  it rather than each making a span of its own. Must run inside a transaction.

  A span whose res has since been recycled or purged no longer dates anything, and a new
  span takes the date over.
  """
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

  # The span is named by the date as stated, at the precision stated. A year is a year
  # and not a January, so nothing is filled out to make the name uniform.
  defp create_time_span(time_span_key, date) do
    {:ok, %{res: res}} = Catalog.create_named_res(:time_span, automatic(date))

    time_span_key |> Ecto.Changeset.change(time_span_id: res.id) |> Repo.update!()

    res.id
  end

  @doc """
  Places as a companion a holding placed before the registry named files of its name as
  companions (§4.6), as placement would place it now: its acquisition says what kind of
  companion it is, its work is of that kind's category, and it is linked to what it
  describes in its directory.

  A holding whose category a person corrected is left as they said it is, because a
  correction outranks what placement decides (spec-01 §7.5). One already a companion, and
  one whose name the registry names as no companion, are left as they are.
  """
  @spec recognize_companion(Acquisition.t()) ::
          :recognized | :already | :not_a_companion | :corrected | :purged
  # A purged holding's bytes are gone with it, so it is answered before they are read.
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

  @doc """
  Records the label and the carrier a placed track's container states, or the publisher a
  placed reading's does, for a holding placed before placement read them.

  The same reading, taken afterwards: the same tags, the same agent and the same relation
  placement would have written, on the release the track is part of and the medium it is
  on, or on the reading itself. A holding on no release that is no reading is not one an
  issuer is recorded for.
  """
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

  # Answered by the catalogue rather than by the acquisition, which recorded no category
  # before placement began keeping one: a reading is the manifestation a narration key
  # names.
  defp a_reading?(carried) do
    Repo.exists?(from k in NarrationKey, where: k.narration_manifestation_id == ^carried)
  end

  # A reading is issued by its publisher and pressed on nothing, so only the issuer is read.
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

  # The release and medium a carried manifestation is on, which the catalogue answers
  # whatever the acquisition recorded about itself: a track is a part of a medium that is
  # a part of the release, and a release ripped to one file is carried whole, its one
  # medium its first part. A holding that is neither is on no release. A serial issue is
  # a part of its serial too, and a serial is a part of nothing, so it is told apart by
  # the second step.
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

  # A whole carried in one file is a release where its parts are media holding tracks,
  # rather than a comic archive's pages or a serial's issues.
  defp released_whole(carried, medium) do
    if Catalog.parts_of(medium) != [], do: {carried, medium}
  end

  @doc """
  The label or publisher a holding's container names as having issued it, or nil where it
  names none.
  """
  @spec issuer(Acquisition.t()) :: String.t() | nil
  def issuer(acquisition) do
    case Streams.first(embedded_tags(acquisition), Registry.issuers()) do
      nil -> nil
      name -> name |> String.trim() |> String.normalize(:nfc) |> blank_to_nil()
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(name), do: name

  @doc """
  The collective agent an issuer's name names, joined where one holds it and created
  where none does, as `time_span_for/1` joins a span, and held for the rest of the
  transaction. Must run inside a transaction.

  An agent since recycled or purged issues nothing any more, and a new agent takes the
  name over. One created is named with the provenance given: placement's reading of a
  tag is automatic, and a name a member typed is the household's.
  """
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

  # spec-01 Annex A §A.1: the label created the release and the publisher the reading,
  # which is LRM-R7 and goes on the manifestation. Every track of a release and every part
  # of a reading names the same issuer, so the relation is there by the second and is
  # recorded where it is absent. The agent was established before anything was written,
  # in the order placements keep.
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

  # LRM's category of carrier, on the medium the track is on: a disc or a side is what was
  # pressed, and a release of two discs may be one CD and one DVD. Recorded as the container
  # states it, by the first file to state one, since every track of a medium states the
  # medium's own carrier.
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

  # A sounding or moving holding is measured in time, which its container states.
  # A container that states no duration is a holding of unknown length: the figure
  # is recorded where it is known and never invented, and the absence surfaces
  # where a position is asked for rather than here.
  defp extent_of(%Acquisition{media_class: class, probe: probe})
       when class in [:audio, :video] and is_map(probe) do
    case get_in(probe, ["format", "duration"]) do
      nil -> nil
      _stated -> measured(:millisecond, Streams.duration_ms(probe))
    end
  end

  # §12.1's page reader asks where a page sits in the whole, so a comic archive is measured
  # in pages. A page is an entry the archive holds: a release group's credit card carries no
  # mark distinguishing it from the last page, and counting the entries is what the archive
  # says rather than a guess about which of them is really a page.
  # Identification took the class from this container, so one reaching placement has
  # already been read once and reading it again cannot fail. Where it does, the bytes
  # changed underneath the acquisition, which is not a condition to record an extent around.
  #
  # The content is counted and the documents are not: a metadata document is not a page
  # (§6.9 criterion 35), and counting it would make a three-page comic four pages long.
  defp extent_of(%Acquisition{media_class: :package} = acquisition) do
    {:ok, %{content: content}} = Container.read(acquisition.location)

    measured(:page, length(content))
  end

  defp extent_of(%Acquisition{}), do: nil

  # §8.4's magnitude is how much there is, so nothing is not a quantity of it.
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

  # --- Music (§6.4) ---------------------------------------------------------------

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

  @doc """
  The key a track's release is grouped by (§6.4), from the track's own
  evidence and nothing else.
  """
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

  # The key of a release that holds one file and no other.
  defp alone(acquisition), do: "single:" <> acquisition.id

  @doc """
  Moves a track on a release of its own into the release its evidence names (§6.4).

  Where that release does not exist, the track's own becomes it. Where it does, the
  track takes its place there and the release left empty is recycled. A track whose
  release holds anything else, or whose evidence names none, stays where it is, and so
  does one whose place is taken.
  """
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

  # Where the track is, if it is live and the release it is on holds nothing else.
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

  # What was said of the one release is said of the other: who issued it, and the cover
  # found beside it.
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

  # Joins the release holding the key, or creates it. The key row is written
  # first: a concurrent placement with the same key waits on it, and then finds
  # the release this one made. A key whose release has since been recycled or
  # purged no longer groups anything, and a new release takes it over.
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

  # --- A release in one file (§6.4) ------------------------------------------------

  @doc """
  The cue sheet beside a file that names it in its `FILE` line, read, or nil where none
  does.
  """
  @spec cue_sheet_for(Acquisition.t()) :: Cue.t() | nil
  def cue_sheet_for(acquisition) do
    file_name = acquisition.inbox_path |> Path.basename() |> String.normalize(:nfc)

    from(a in Acquisition,
      where: a.inbox_directory == ^acquisition.inbox_directory,
      where: a.companion_kind == "cue_sheet",
      where: a.state in [:identified, :placed]
    )
    |> in_root(acquisition.root)
    |> Repo.all()
    |> Enum.map(&Cue.parse(Storage.read(&1.location)))
    |> Enum.find(&(&1.file == file_name))
  end

  defp place_cue_release(acquisition, cue) do
    tags = embedded_tags(acquisition)
    name = cue.title || release_name(acquisition, tags)

    release =
      release_for(alone(acquisition), name, tags, separator(acquisition))

    medium = medium_for(release, 1, name)
    duration_ms = Streams.duration_ms(acquisition.probe)

    cue.tracks
    |> Enum.with_index()
    |> Enum.each(fn {cue_track, index} ->
      finish = Enum.at(cue.tracks, index + 1, %{start_ms: duration_ms}).start_ms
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

    # The track's own length, which is what spec-01 §8.4's recorded figure is for. The
    # address says where in the release the track sits; it does not say how long the
    # track is to anything asking about the track, and §13.2's floor and ceiling and
    # every address against it are measured against the recorded figure.
    {:ok, _} = Addressing.record_extent(track.id, :millisecond, finish - cue_track.start_ms)
  end

  # --- Containers (§6.5) --------------------------------------------------------------

  # The series an episode belongs to is resolved before its work exists, for the reason
  # §6.9 gives for an issue: an episode whose number the series already holds has to be a
  # finding rather than a refused write part way through placing it.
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

  @doc """
  Takes the language off the names placement gave a container's works and its
  manifestation. The names of its expressions keep theirs, and so does any name
  placement did not write.
  """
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

  # --- Companions (§4.6) ------------------------------------------------------------

  @doc """
  Links every placed companion in a directory, of the inbox or of a library root, to
  what it describes. A root of nil is the inbox.

  It waits until nothing from the directory remains to be placed, other than
  what a finding holds back, since until then the directory may yet produce a
  second release. Lyrics, a metadata sidecar and a subtitle named after a media
  file describe what was placed from that file; any other companion describes
  the release placed from the directory, and where the directory produced more
  than one, it is not linked and the ambiguity is a finding. A companion in a
  directory that produced no release describes nothing and is not linked.

  A directory is one directory only within its root: the same relative path under
  the inbox and under a root, or under two roots, is two directories.
  """
  @spec link_companions(String.t() | nil, String.t()) :: :ok
  def link_companions(root, directory) do
    if unplaced_in?(root, directory) do
      :ok
    else
      {companions, media} =
        root |> placed_in(directory) |> Enum.split_with(&(&1.media_class == :companion))

      Actor.as(Principals.system!().id, fn ->
        Enum.each(companions, &link_companion(&1, media))
      end)

      :ok
    end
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

  # The acquisitions of one root, the inbox's where the root is nil.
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

  defp described_by(%Acquisition{companion_kind: "lyrics"} = lyrics, media),
    do: named_after(lyrics, media)

  # A metadata sidecar or a subtitle describes the file it is named after — a
  # player writes `film.xml` and `film.en.srt` beside `film.mkv` — and where it
  # is named after nothing, the release of its directory, as `.plexmatch` is.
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

  # A companion may carry marks its media file does not: `film.en.forced.srt`
  # is the subtitle of `film.mkv`. The longest media name the companion's own
  # begins with is the one it was named after.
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
    case media |> Enum.map(&(&1 |> manifestation_of() |> topmost())) |> Enum.uniq() do
      [] -> :none
      [release] -> {:ok, release}
      releases -> {:ambiguous, releases}
    end
  end

  defp topmost(manifestation_id) do
    case Catalog.wholes_of(manifestation_id) do
      [] -> manifestation_id
      [%{whole_id: whole} | _] -> topmost(whole)
    end
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

  # Compared in normal form C: a lyrics file and its track are one name
  # whether a filesystem stored it composed or decomposed.
  defp base_name(inbox_path),
    do: inbox_path |> Path.basename() |> Path.rootname() |> String.normalize(:nfc)

  # --- Common -----------------------------------------------------------------------

  # §6.3 decides the category from evidence, and from the broad class only where
  # evidence decides nothing. Two kinds of evidence are read: the file's own embedded
  # tags, which is what distinguishes an audiobook from a music recording — both are one
  # audio file of a text or a performance, and the bytes alone cannot say which — and
  # where the household filed it, which is what distinguishes an episode of a series from
  # a video of a birthday.
  defp categorize(work_id, acquisition) do
    {:ok, _} = Catalog.categorize(work_id, @category_scheme, category_of(acquisition), :automatic)
  end

  # What §6.3 decided while the file was still in the inbox, where the documents beside it
  # are. Nothing is decided again here: the evidence is a directory this file has left, and
  # a category decided twice from two readings of different things is two categories.
  #
  # A holding with no category never reaches placement — §4.3 does not take a file the
  # deployment cannot say what it is — so there is nothing to fall back to and nothing
  # here guesses.
  defp category_of(%Acquisition{category: category}) when is_binary(category), do: category

  defp filed_as(%Acquisition{} = acquisition),
    do: Registry.path_evidence(acquisition.inbox_path, acquisition.media_class) || %{}

  @doc """
  The tags a holding carries, from whichever reader answered them: a container with
  streams states them in its own header, a container of files states them in a document
  the registry names inside it (§6.9 criterion 35), and a media manager states them in a
  document beside it (§6.3), which examination read and recorded while the file was
  still next to it. §6.3 weighs them alike, so nothing here asks which it was; what
  decides between them where they disagree is nearness, and the file's own container is
  nearest.
  """
  @spec embedded_tags(Acquisition.t()) :: map()
  def embedded_tags(%Acquisition{} = acquisition),
    do: Map.merge(acquisition.container_tags, Streams.tags(acquisition.probe))

  defp title(acquisition) do
    Streams.first(embedded_tags(acquisition), ["title"]) ||
      stem_or_file_name(acquisition.inbox_path)
  end

  # A dot file is all extension: `.plexmatch` has no stem, and a holding is
  # named under something rather than under nothing (spec-01 §6.1).
  defp stem_or_file_name(inbox_path) do
    case base_name(inbox_path) do
      "" -> inbox_path |> Path.basename() |> String.normalize(:nfc)
      stem -> stem
    end
  end

  defp automatic(name), do: %{nomen_string: name, provenance: :automatic}

  # §6.1: the interval configured for the broad class, or for a file adopted in place,
  # the one configured for its library root.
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
