defmodule Pluteus.Matching.Music do
  @moduledoc "Which recording, track, release, release group and work a piece of music is."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Discography
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Conclusions
  alias Pluteus.Matching.Keyed
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.MusicKeys
  alias Pluteus.Matching.Sources
  alias Pluteus.Repo

  @corpus "musicbrainz"

  @track_schemes %{
    "musicbrainz_recording" => :recording,
    "isrc" => :recording,
    "musicbrainz_track" => :track,
    "musicbrainz_work" => :work,
    "musicbrainz_release" => :release,
    "musicbrainz_release_group" => :release_work,
    "musicbrainz_disc" => :medium
  }

  @release_schemes %{
    "musicbrainz_release" => :release,
    "musicbrainz_release_group" => :release_work,
    "musicbrainz_disc" => :medium
  }

  @doc "Keys placed pieces of music that have a scheme with no current record, up to a limit."
  @spec key_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def key_due(limit \\ 200) do
    holdings = holdings()
    keyed = Keyed.current(@corpus, Enum.flat_map(holdings, &Map.values(&1.targets)))

    {due, _keyed} =
      Enum.reduce(holdings, {[], keyed}, fn holding, {due, keyed} ->
        missing = Enum.reject(holding.targets, &MapSet.member?(keyed, swap(&1)))

        if missing == [] or length(due) >= limit,
          do: {due, keyed},
          else: {[{holding, missing} | due], MapSet.union(keyed, MapSet.new(missing, &swap/1))}
      end)

    due
    |> Enum.reverse()
    |> Enum.map(fn {holding, missing} ->
      {holding.asset_id,
       Ingest.isolated(:match, %{acquisition_id: holding.asset_id}, fn ->
         key(holding, missing)
       end)}
    end)
  end

  defp swap({scheme, res}), do: {res, scheme}

  defp holdings do
    tracks =
      Repo.all(
        from a in Acquisition,
          join: s in Asset,
          on: s.id == a.id,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          join: medium in ManifestationPart,
          on: medium.part_id == d.manifestation_id,
          join: release in ManifestationPart,
          on: release.part_id == medium.whole_id,
          join: e in Embodiment,
          on: e.manifestation_id == d.manifestation_id,
          join: x in Expression,
          on: x.id == e.expression_id,
          join: re in Embodiment,
          on: re.manifestation_id == release.whole_id,
          join: rx in Expression,
          on: rx.id == re.expression_id,
          where: a.state == :placed and a.media_class == :audio,
          where: a.id not in subquery(Keyed.blocked()),
          order_by: a.id,
          select: %{
            asset_id: a.id,
            location: s.location,
            kind: :track,
            manifestation: d.manifestation_id,
            res: %{
              recording: x.id,
              track: d.manifestation_id,
              work: x.work_id,
              medium: medium.whole_id,
              release: release.whole_id,
              release_work: rx.work_id
            }
          }
      )

    releases =
      Repo.all(
        from a in Acquisition,
          join: s in Asset,
          on: s.id == a.id,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          join: medium in ManifestationPart,
          on: medium.whole_id == d.manifestation_id,
          join: re in Embodiment,
          on: re.manifestation_id == d.manifestation_id,
          join: rx in Expression,
          on: rx.id == re.expression_id,
          where: a.state == :placed and a.media_class == :audio,
          where: a.id not in subquery(Keyed.blocked()),
          order_by: a.id,
          select: %{
            asset_id: a.id,
            location: s.location,
            kind: :release,
            manifestation: d.manifestation_id,
            res: %{
              medium: medium.part_id,
              release: d.manifestation_id,
              release_work: rx.work_id
            }
          }
      )

    held = tracks ++ releases
    live = Lifecycle.live_among(Enum.map(held, & &1.manifestation))

    for holding <- held, MapSet.member?(live, holding.manifestation) do
      schemes = if holding.kind == :track, do: @track_schemes, else: @release_schemes

      Map.put(
        holding,
        :targets,
        Map.new(schemes, fn {scheme, at} -> {scheme, holding.res[at]} end)
      )
    end
  end

  defp key(holding, missing) do
    acquisition = Repo.get!(Acquisition, holding.asset_id)

    with {:ok, carried} <- MusicKeys.carried(acquisition, holding.location),
         {:ok, disc} <- disc(holding, acquisition, Map.get(carried, "musicbrainz_disc", [])) do
      carried = Map.put(carried, "musicbrainz_disc", disc.values)
      for {scheme, res} <- missing, do: keyed(holding, res, scheme, carried, disc)
      :keyed
    else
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

  defp keyed(holding, res, scheme, carried, disc) do
    case Map.get(carried, scheme, []) do
      [] -> record_key(holding.asset_id, res, scheme, %{}, :empty, unkeyed(scheme, disc))
      values -> record_key(holding.asset_id, res, scheme, query(scheme, values, disc), :keyed)
    end
  end

  defp disc(%{kind: :track}, _acquisition, tagged), do: {:ok, %{values: tagged}}

  defp disc(%{kind: :release}, acquisition, tagged) do
    case Place.cue_sheet_for(acquisition) do
      nil -> {:ok, %{values: tagged, not_computable: "no_cue_sheet"}}
      cue -> computed(MusicKeys.disc(acquisition, cue), tagged)
    end
  end

  defp computed({:ok, %{toc: toc, discid: discid}}, tagged) do
    case Enum.uniq([discid | tagged]) do
      [^discid] ->
        {:ok, %{values: [discid], toc: toc}}

      several ->
        {:error,
         {"identifiers_contradict", %{"scheme" => "musicbrainz_disc", "values" => several}}}
    end
  end

  defp computed({:not_computable, reason}, tagged),
    do: {:ok, %{values: tagged, not_computable: to_string(reason)}}

  defp computed({:error, _unkeyable} = refused, _tagged), do: refused

  defp query("musicbrainz_disc", values, %{toc: toc}), do: %{"values" => values, "toc" => toc}
  defp query(_scheme, values, _disc), do: %{"values" => values}

  defp unkeyed("musicbrainz_disc", %{not_computable: reason}), do: %{"not_computable" => reason}
  defp unkeyed(_scheme, _disc), do: nil

  defp record_key(asset_id, res, scheme, query, state, conclusion \\ nil),
    do: Keyed.record(@corpus, asset_id, res, scheme, query, state, conclusion)

  @doc "Resolves keyed records against the snapshot in use, up to a limit."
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

  defp resolve(record, stated_on) do
    answers = Map.new(record.query["values"], &{&1, answer(record.scheme, &1)})
    held = Enum.any?(Map.values(answers), &(&1 not in [nil, []]))

    record
    |> MatchRecord.resolved_changeset(%{
      response: %{"answers" => answers},
      basis: :equality,
      snapshot_on: stated_on,
      state: if(held, do: :resolved, else: :empty)
    })
    |> Repo.update!()
    |> Map.fetch!(:state)
  end

  defp answer("isrc", isrc), do: Discography.recordings_with_isrc(isrc)
  defp answer("musicbrainz_disc", discid), do: Discography.media_with_disc(discid)
  defp answer(scheme, mbid), do: Discography.identifier(scheme, mbid)

  @doc "The schemes through which the copy established what a release is, or why it did not."
  @spec release_identified_by(Ecto.UUID.t()) ::
          {:identified, [String.t()]} | :candidate | :failed | :not_yet_examined | :unknown
  def release_identified_by(release_manifestation_id) do
    records = records_about_a_release(release_manifestation_id)
    applied = for {scheme, :applied} <- records, into: MapSet.new(), do: scheme

    if MapSet.size(applied) > 0,
      do:
        {:identified,
         @track_schemes |> Map.keys() |> Enum.sort() |> Enum.filter(&(&1 in applied))},
      else: unidentified(MapSet.new(records, &elem(&1, 1)))
  end

  defp unidentified(states) do
    cond do
      :candidate in states -> :candidate
      :failed in states -> :failed
      MapSet.size(states) == 0 -> :not_yet_examined
      :keyed in states or :resolved in states -> :not_yet_examined
      MapSet.equal?(states, MapSet.new([:empty])) -> :unknown
    end
  end

  defp records_about_a_release(release_manifestation_id) do
    media =
      from p in ManifestationPart,
        where: p.whole_id == ^release_manifestation_id,
        select: p.part_id

    tracks = from p in ManifestationPart, where: p.whole_id in subquery(media), select: p.part_id

    work =
      from e in Embodiment,
        join: x in Expression,
        on: x.id == e.expression_id,
        where: e.manifestation_id == ^release_manifestation_id,
        select: x.work_id

    recordings =
      from e in Embodiment, where: e.manifestation_id in subquery(tracks), select: e.expression_id

    Repo.all(
      from m in MatchRecord,
        where: m.source == @corpus and is_nil(m.superseded_by_id),
        where:
          m.res_id == ^release_manifestation_id or m.res_id in subquery(media) or
            m.res_id in subquery(tracks) or m.res_id in subquery(work) or
            m.res_id in subquery(recordings),
        select: {m.scheme, m.state}
    )
  end

  @doc "Applies resolved records, up to a limit."
  @spec apply_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def apply_due(limit \\ 200),
    do: Keyed.apply_due(@corpus, limit, &conclude(&1, Sources.agent!(@corpus)))

  defp conclude(%MatchRecord{scheme: "isrc"} = record, agent) do
    answers = record.response["answers"]
    held = for {isrc, [_ | _] = recordings} <- answers, do: {isrc, recordings}
    written = for {isrc, _} <- held, do: written(record.res_id, "isrc", isrc, agent)

    derived =
      held
      |> Enum.flat_map(fn
        {_isrc, [%{"mbid" => mbid}]} -> [mbid]
        {_isrc, _several} -> []
      end)
      |> Enum.uniq()

    case derived do
      [] ->
        finish(record, %{"written" => written, "equations" => []})

      [mbid] ->
        recording =
          written(record.res_id, "musicbrainz_recording", mbid, agent, {:through, record})

        finish(record, %{
          "written" => written ++ [Map.put(recording, "through", "isrc")],
          "equations" => equations_after(recording, record)
        })

      several ->
        contradicted!(record, "musicbrainz_recording", several)
        finish(record, %{"written" => written, "equations" => [], "contradicted" => several})
    end
  end

  defp conclude(%MatchRecord{scheme: "musicbrainz_disc"} = record, agent) do
    [{discid, media}] = Map.to_list(record.response["answers"])
    medium = record.res_id
    disc = written(medium, "musicbrainz_disc", discid, agent)

    case media do
      [one] ->
        {written, equations} = from_medium(medium, one, record, agent)
        finish(record, %{"written" => [disc | written], "equations" => equations})

      _several ->
        finish(record, %{"written" => [disc], "equations" => [], "media" => length(media)})
    end
  end

  defp conclude(record, agent) do
    [mbid] =
      record.response["answers"]
      |> Map.values()
      |> Enum.reject(&is_nil/1)
      |> Enum.map(& &1["mbid"])
      |> Enum.uniq()

    written = written(record.res_id, record.scheme, mbid, agent)
    finish(record, %{"written" => [written], "equations" => equations_after(written, record)})
  end

  defp from_medium(medium, held, record, agent) do
    through = {:through, record}
    [%{whole_id: release}] = Catalog.wholes_of(medium)
    release = written(release, "musicbrainz_release", held["release"]["mbid"], agent, through)
    parts = Catalog.parts_of(medium)

    if length(parts) == length(held["tracks"]) do
      by_position = Map.new(held["tracks"], &{&1["position"], &1["recording"]["mbid"]})

      {written, equations} =
        parts
        |> Enum.map(fn part ->
          [expression] = Catalog.expressions_in(part.part_id)
          mbid = Map.fetch!(by_position, part.position)
          recording = written(expression.id, "musicbrainz_recording", mbid, agent, through)
          {recording, equations_after(recording, record)}
        end)
        |> Enum.unzip()

      {[release | written], List.flatten(equations)}
    else
      {[release], []}
    end
  end

  defp written(res, scheme, value, agent, reached \\ :directly),
    do: Conclusions.written(res, scheme, value, agent, reached)

  defp equations_after(written, record), do: Conclusions.equations_after(written, record)
  defp finish(record, conclusion), do: Conclusions.finish(record, conclusion)

  defp contradicted!(record, scheme, values),
    do: Conclusions.contradicted!(record, scheme, values)
end
