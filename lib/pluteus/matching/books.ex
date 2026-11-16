defmodule Pluteus.Matching.Books do
  @moduledoc """
  Which edition and which work a book is, from the ISBN it carries and the Open Library
  copy the household holds (spec-05 §9.3), in spec-05 §7's stages.

    * **Key** reads each placed text holding's ISBN (`Pluteus.Matching.BookKeys`) and
      records it on a match record about the holding's manifestation, the level an ISBN
      identifies (§4.1). A holding carrying none is recorded empty, so it is not read
      again on every pass.
    * **Resolve** answers each keyed record from the snapshot in use with the editions
      carrying the ISBN and the works each belongs to (`Pluteus.Corpus.Bibliography`),
      unaltered. A corpus holding nothing for it is silent (§5.2), and the record is
      empty. A newer snapshot makes every record resolved from an older one due again.
    * **Apply** writes the ISBN on the manifestation, and where exactly one edition
      carries it, that edition's identifier there too, and the work's on the work the
      manifestation embodies — each assigned by Open Library (§8.2). Two works carrying
      one Open Library work identifier are one work (§8.4, `Pluteus.Matching.Equation`).

  **The level trap (§9.3).** An ISBN identifies one edition in one format, so two
  holdings carrying one ISBN are not concluded to be one manifestation, and two carrying
  different ISBNs are not concluded to be two works. Only the work identifier equates
  anything, and only at the work.

  A work is written only where the manifestation embodies one expression: an anthology
  embodying several is one edition of several works, and the edition's work is not
  theirs. An edition stating several works, or several editions carrying one ISBN, leave
  the work unwritten, and the record says how many there were.

  Nothing here asks anyone outside the house, runs inside placement's transaction, or runs
  because someone looked at anything (§14). Catalog writes are the System principal's.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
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
  alias Pluteus.Principals
  alias Pluteus.Repo

  @corpus "open_library"
  @scheme "isbn"

  # --- Key ------------------------------------------------------------------------------

  @doc """
  Keys every placed text holding whose manifestation has no current Open Library match
  record and no open matching finding, up to `limit` of them.
  """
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

  # --- Resolve --------------------------------------------------------------------------

  @doc """
  Resolves keyed records against the Open Library snapshot in use, first making a
  successor for every record resolved from an older one. With no snapshot imported
  nothing is due.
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

  # --- Apply ----------------------------------------------------------------------------

  @doc """
  Applies resolved records: writes the identifiers each answer holds, and performs the
  equations they license.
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

  # A book's evidence names one ISBN (BookKeys refuses two), so the answer is about one.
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
