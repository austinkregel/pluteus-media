defmodule Pluteus.Matching.Television do
  @moduledoc "Which series and episode a video is, from its match file and the IMDb copy."

  import Ecto.Query, only: [from: 2]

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
  alias Pluteus.Repo

  @corpus "imdb"
  @scheme "imdb_title"

  @doc "Keys placed videos whose work has no current IMDb record, up to a limit."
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

  defp episode_query(_series, %{episode: nil}), do: %{}

  defp episode_query(series, %{season: season, episode: episode}),
    do: %{"series" => series, "season" => season, "episode" => episode}

  defp episode_state(%{episode: nil}), do: :empty
  defp episode_state(%{episode: _numbered}), do: :keyed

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

  @doc "Resolves keyed records against the IMDb snapshot in use, up to a limit."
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

  defp not_in_source!(record, query) do
    Ingest.record_finding(%{
      stage: :match,
      kind: "episode_not_in_source",
      permanent: true,
      acquisition_id: record.asset_id,
      detail: Map.put(query, "match_record", record.id)
    })
  end

  @doc "Applies resolved records: writes each answer's identifier at its type's level."
  @spec apply_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def apply_due(limit \\ 200),
    do: Keyed.apply_due(@corpus, limit, &conclude(&1, Sources.agent!(@corpus)))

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
