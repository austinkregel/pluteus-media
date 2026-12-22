defmodule Pluteus.Matching.Books do
  @moduledoc "Which edition and work a book is, from the ISBN it carries and the Open Library copy."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Bibliography
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.BookKeys
  alias Pluteus.Matching.Conclusions
  alias Pluteus.Matching.Keyed
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Sources
  alias Pluteus.Repo

  @corpus "open_library"
  @scheme "isbn"

  @doc "Keys placed text holdings whose manifestation has no current record, up to a limit."
  @spec key_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def key_due(limit \\ 200) do
    holdings = holdings()
    keyed = Keyed.current(@corpus, Enum.map(holdings, & &1.manifestation))

    holdings
    |> Enum.reject(&MapSet.member?(keyed, {&1.manifestation, @scheme}))
    |> Enum.uniq_by(& &1.manifestation)
    |> Enum.take(limit)
    |> Enum.map(fn holding ->
      {holding.asset_id,
       Ingest.isolated(:match, %{acquisition_id: holding.asset_id}, fn -> key(holding) end)}
    end)
  end

  defp holdings do
    held =
      Repo.all(
        from a in Acquisition,
          join: s in Asset,
          on: s.id == a.id,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          where: a.state == :placed and a.media_class == :text,
          where: a.id not in subquery(Keyed.blocked()),
          order_by: a.id,
          select: %{asset_id: a.id, location: s.location, manifestation: d.manifestation_id}
      )

    live = Lifecycle.live_among(Enum.map(held, & &1.manifestation))
    Enum.filter(held, &MapSet.member?(live, &1.manifestation))
  end

  defp key(holding) do
    acquisition = Repo.get!(Acquisition, holding.asset_id)

    case BookKeys.carried(acquisition, holding.location, holding.manifestation) do
      {:ok, %{@scheme => isbns}} ->
        record(holding, %{"values" => isbns}, :keyed)
        :keyed

      {:ok, %{}} ->
        record(holding, %{}, :empty)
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

  defp record(holding, query, state),
    do: Keyed.record(@corpus, holding.asset_id, holding.manifestation, @scheme, query, state)

  @doc "Resolves keyed records against the Open Library snapshot in use, up to a limit."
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
    answers = Map.new(record.query["values"], &{&1, Bibliography.editions_with_isbn(&1)})
    held = Enum.any?(Map.values(answers), &(&1 != []))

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

  @doc "Applies resolved records: writes the identifiers each answer holds, and their equations."
  @spec apply_due(pos_integer()) :: [{Ecto.UUID.t(), term()}]
  def apply_due(limit \\ 200),
    do: Keyed.apply_due(@corpus, limit, &conclude(&1, Sources.agent!(@corpus)))

  defp conclude(record, agent) do
    [{isbn, editions}] = Map.to_list(record.response["answers"])
    manifestation = record.res_id
    through = {:through, record}
    written = Conclusions.written(manifestation, @scheme, isbn, agent)

    case editions do
      [%{"edition" => edition, "works" => works}] ->
        edition =
          Conclusions.written(manifestation, "openlibrary_edition", edition, agent, through)

        {work_written, equations} = work(manifestation, works, record, agent)

        Conclusions.finish(record, %{
          "written" => [written, Map.put(edition, "through", @scheme) | work_written],
          "equations" => equations
        })

      several ->
        Conclusions.finish(record, %{
          "written" => [written],
          "equations" => [],
          "editions" => length(several)
        })
    end
  end

  defp work(manifestation, works, record, agent) do
    case {works, Catalog.expressions_in(manifestation)} do
      {[work], [expression]} ->
        written =
          expression.work_id
          |> Conclusions.written("openlibrary_work", work, agent, {:through, record})
          |> Map.put("through", @scheme)

        {[written], Conclusions.equations_after(written, record)}

      {works, expressions} ->
        {[%{"works" => length(works), "expressions" => length(expressions)}], []}
    end
  end
end
