defmodule Pluteus.Matching.Television do
  @moduledoc """
  Which series and which episode a holding is, from the identifier the match file
  naming it states for the show and the IMDb copy the household holds (spec-05 §9.2), in
  spec-05 §7's stages.

    * **Key** reads the match file naming each placed video (`Pluteus.Ingest.Sidecar`):
      the show's identifier among its own fields, and the season and episode its line
      for the file states. Two keys are recorded: the show's identifier about the
      episode's series, and the identifier with the numbers about the episode's own
      work. A holding no match file names, one naming no identifier, or a line stating
      a season and no episode, records what it has and is not read again.
    * **Resolve** answers each keyed record from the snapshot in use, unaltered: a show's
      identifier with the type the publisher gives the title; an episode's with the
      episodes the publisher numbers at that season and episode in that series. A corpus
      holding nothing for a key is silent (§5.2). A series the corpus holds that numbers
      no episode where the household's does is a disagreement worth a person's
      attention, and a finding (§9.2).
    * **Apply** writes a show's identifier on the serial work where the publisher says
      the title is a series, and a title of another type is a finding, since the match
      file and the publisher disagree about what the show is. It writes an episode's on
      the episode's work: every title the episode dataset numbers is an episode, which
      is a work (§4.1). Two episode works carrying one identifier are one work (§8.4,
      `Pluteus.Matching.Equation`).

  **The household's numbering is never changed** (§9.2). The season and episode are the
  key the identifier is looked up by, and the match record holds the correspondence
  between them and the identifier; the arrangement the household's serial carries is
  left as placement made it.

  **Two serial works carrying one series identifier are not equated.** A decision that
  two works are one realizes the other's expressions under the kept work and recycles
  the work it leaves, and an episode's connection to its series is an inspiration from
  the series' work, which that decision does not carry; equating two series would leave
  every episode of one connected to a work in the recycle bin. Each keeps the
  identifier, and the two read as one series wherever the identifier is read.

  Nothing here asks anyone outside the house, runs inside placement's transaction, or runs
  because someone looked at anything (§14). Catalog writes are the System principal's.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Filmography
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Conclusions
  alias Pluteus.Matching.Keyed
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Registry
  alias Pluteus.Matching.Sources
  alias Pluteus.Principals
  alias Pluteus.Repo

  @corpus "imdb"
  @scheme "imdb_title"

  # --- Key ------------------------------------------------------------------------------

  @doc """
  Keys every placed video whose work has no current IMDb match record and no open
  matching finding, up to `limit` of them.

  A holding adopted in a library root has its match file read in that root. One in a root
  that is not mounted is not keyed, since an absent share holds no match file and that
  would be recorded as the holding having none; the others are keyed, and then the pass
  raises naming the root, so the next pass keys its holdings once it is mounted.
  """
  @spec key_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def key_due(limit \\ 200) do
    holdings = holdings()
    keyed = Keyed.current(@corpus, Enum.map(holdings, & &1.work))

    due =
      holdings
      |> Enum.reject(&MapSet.member?(keyed, {&1.work, @scheme}))
      |> Enum.uniq_by(& &1.work)
      |> Enum.take(limit)

    {mounted, unmounted} =
      due
      |> Enum.map(& &1.root)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.map(&Library.root!/1)
      |> Enum.split_with(&Library.mounted?/1)

    roots = Map.new(mounted, &{&1.name, &1})

    outcomes =
      for holding <- due, is_nil(holding.root) or Map.has_key?(roots, holding.root) do
        lying_in = if holding.root, do: Map.fetch!(roots, holding.root), else: Ingest.inbox()

        {holding.asset_id,
         Ingest.isolated(:match, %{acquisition_id: holding.asset_id}, fn ->
           key(holding, lying_in)
         end)}
      end

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    outcomes
  end

  # A video's own work is the one its manifestation embodies as content: a commentary
  # riding in it is a work of its own, embodied as an augmentation.
  defp holdings do
    held =
      Repo.all(
        from a in Acquisition,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          join: e in Embodiment,
          on: e.manifestation_id == d.manifestation_id and not e.augmentation,
          join: x in Expression,
          on: x.id == e.expression_id,
          where: a.state == :placed and a.media_class == :video,
          where: a.id not in subquery(Keyed.blocked()),
          distinct: true,
          order_by: [a.id, x.work_id],
          select: %{asset_id: a.id, root: a.root, inbox_path: a.inbox_path, work: x.work_id}
      )

    live = Lifecycle.live_among(Enum.map(held, & &1.work))
    Enum.filter(held, &MapSet.member?(live, &1.work))
  end

  # `lying_in` is where the file the holding was placed from lies, which is where the
  # match file naming it is: the inbox, or the root it was adopted in.
  defp key(holding, lying_in) do
    case stated(lying_in, holding.inbox_path) do
      {:ok, nil} ->
        record(holding, holding.work, %{}, :empty)
        :keyed

      {:ok, %{series: series, member: member}} ->
        record(holding, holding.work, episode_query(series, member), episode_state(member))

        for serial <- serials(holding.work),
            do: record(holding, serial, %{"values" => [series]}, :keyed)

        :keyed

      {:error, {kind, detail}} ->
        Ingest.record_finding(%{
          stage: :match,
          kind: kind,
          permanent: true,
          acquisition_id: holding.asset_id,
          detail: detail
        })

        :unkeyable
    end
  end

  # The nearest match file naming the file is the statement about it, as it is in
  # placement (`Pluteus.Ingest.Sidecar`).
  defp stated(lying_in, inbox_path) do
    %{series: field} = Registry.match_file_keys!(@corpus)

    case Sidecar.match_files(lying_in, inbox_path) do
      [] ->
        {:ok, nil}

      [%{fields: fields, member: member} | _farther] ->
        case fields[field] do
          nil -> {:ok, nil}
          value -> formed(value, member)
        end
    end
  end

  defp formed(value, member) do
    if value =~ ~r/\Att[0-9]{7,}\z/,
      do: {:ok, %{series: value, member: member}},
      else: {:error, {"identifier_malformed", %{"scheme" => @scheme, "values" => [value]}}}
  end

  # A line stating a season and no episode names no episode, so the episode carries no key
  # to look it up by.
  defp episode_query(_series, %{episode: nil}), do: %{}

  defp episode_query(series, %{season: season, episode: episode}),
    do: %{"series" => series, "season" => season, "episode" => episode}

  defp episode_state(%{episode: nil}), do: :empty
  defp episode_state(%{episode: _numbered}), do: :keyed

  # The series an episode's work is inspired by: the works placement makes serials of
  # for its category (spec-04 §6.9).
  defp serials(work) do
    case IngestRegistry.serial_of(Catalog.category_of(work, Place.category_scheme())) do
      nil ->
        []

      %{category: serial} ->
        for %{inspiration_id: inspiration} <- Catalog.inspirations_of(work),
            Catalog.category_of(inspiration, Place.category_scheme()) == serial,
            do: inspiration
    end
  end

  defp record(holding, res, query, state),
    do: Keyed.record(@corpus, holding.asset_id, res, @scheme, query, state)

  # --- Resolve --------------------------------------------------------------------------

  @doc """
  Resolves keyed records against the IMDb snapshot in use, first making a successor for
  every record resolved from an older one. With no snapshot imported nothing is due.
  """
  @spec resolve_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def resolve_due(limit \\ 200) do
    case Corpus.current(@corpus) do
      nil ->
        []

      snapshot ->
        :ok = Keyed.succeed_stale(@corpus, snapshot.stated_on, limit)

        Repo.all(
          from m in MatchRecord,
            where: m.source == @corpus and m.state == :keyed and is_nil(m.superseded_by_id),
            where: m.asset_id not in subquery(Keyed.blocked()),
            order_by: m.id,
            limit: ^limit
        )
        |> Enum.map(fn record ->
          {record.id,
           Ingest.isolated(:match, %{acquisition_id: record.asset_id}, fn ->
             resolve(record, snapshot.stated_on)
           end)}
        end)
    end
  end

  defp resolve(%MatchRecord{query: %{"values" => [series]}} = record, stated_on) do
    type = Filmography.type_of(series)

    answered(
      record,
      %{"titles" => [%{"title" => series, "type" => type}]},
      type != nil,
      stated_on
    )
  end

  defp resolve(%MatchRecord{query: %{"episode" => _numbered} = query} = record, stated_on) do
    %{"series" => series, "season" => season, "episode" => episode} = query
    type = Filmography.type_of(series)

    episodes = for title <- Filmography.episodes(series, season, episode), do: %{"title" => title}

    if episodes == [] and type != nil and Registry.level_of_type(@scheme, type) == "serial_work",
      do: not_in_source!(record, query)

    response = %{"series" => %{"title" => series, "type" => type}, "titles" => episodes}
    answered(record, response, episodes != [], stated_on)
  end

  defp answered(record, response, held, stated_on) do
    record
    |> MatchRecord.resolved_changeset(%{
      response: response,
      basis: :equality,
      snapshot_on: stated_on,
      state: if(held, do: :resolved, else: :empty)
    })
    |> Repo.update!()
    |> Map.fetch!(:state)
  end

  # §9.2: the household holds an episode at a number the source's series does not. It
  # usually means a multi-episode file, or a numbering the source does not share.
  defp not_in_source!(record, query) do
    Ingest.record_finding(%{
      stage: :match,
      kind: "episode_not_in_source",
      permanent: true,
      acquisition_id: record.asset_id,
      detail: Map.put(query, "match_record", record.id)
    })
  end

  # --- Apply ----------------------------------------------------------------------------

  @doc """
  Applies resolved records: writes the identifier each answer holds at the level its
  title's type puts it, and performs the equations it licenses.
  """
  @spec apply_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def apply_due(limit \\ 200) do
    Repo.all(
      from m in MatchRecord,
        where: m.source == @corpus and m.state == :resolved and is_nil(m.superseded_by_id),
        where: m.asset_id not in subquery(Keyed.blocked()),
        order_by: m.id,
        limit: ^limit
    )
    |> Enum.map(fn record ->
      {record.id,
       Ingest.isolated(:match, %{acquisition_id: record.asset_id}, fn -> apply_answer(record) end)}
    end)
  end

  defp apply_answer(record) do
    Actor.as(Principals.system!().id, fn ->
      {:ok, state} = Repo.transaction(fn -> conclude(record, Sources.agent!(@corpus)) end)
      state
    end)
  end

  # A show's identifier is stated by the match file and written as stated, on the serial
  # work where the publisher says the title is a series. Two serial works carrying it are
  # not equated (see the module's documentation).
  defp conclude(%MatchRecord{query: %{"values" => _series}} = record, agent) do
    [%{"title" => title, "type" => type}] = record.response["titles"]

    case Registry.level_of_type(@scheme, type) do
      "serial_work" ->
        written = Conclusions.written(record.res_id, @scheme, title, agent)
        Conclusions.finish(record, %{"written" => [written], "equations" => []})

      other ->
        level_disagrees!(record, title, type, "serial_work", other)
        Conclusions.finish(record, %{"written" => [], "equations" => [], "type" => type})
    end
  end

  # An episode's identifier is reached through the show's and the numbers, so it is a
  # second source for the episode's work. Every title the episode dataset numbers is an
  # episode, which is a work (§4.1). Several numbered at one place in one series settle
  # nothing, and the record says how many there were.
  defp conclude(record, agent) do
    case record.response["titles"] do
      [%{"title" => title}] ->
        written = Conclusions.written(record.res_id, @scheme, title, agent, {:through, record})
        equations = Conclusions.equations_after(written, record)
        Conclusions.finish(record, %{"written" => [written], "equations" => equations})

      several ->
        Conclusions.finish(record, %{
          "written" => [],
          "equations" => [],
          "titles" => length(several)
        })
    end
  end

  defp level_disagrees!(record, title, type, wanted, answered) do
    Ingest.record_finding(%{
      stage: :match,
      kind: "identifier_level_disagrees",
      permanent: true,
      acquisition_id: record.asset_id,
      detail: %{
        "scheme" => @scheme,
        "value" => title,
        "type" => type,
        "level" => wanted,
        "type_level" => answered,
        "match_record" => record.id
      }
    })
  end
end
