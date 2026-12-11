defmodule Pluteus.Dedup.Agents do
  @moduledoc """
  Two records of one agent, decided to be one (spec-03 §8.3's *same agent*).

  Placement makes an artist for each key a credit carries — a MusicBrainz identifier, or a
  name where there is none (spec-04 §6.4) — and never takes two keys to be one artist.
  Two are joined afterwards: by detection, where a record a source identifies and one
  known only by name carry exactly the same name (spec-05 §10), and by a person, who may
  know two of different names are one. This is what carries out either decision: every
  reference to the other record is moved to the one kept, and the other, holding nothing,
  is recycled. Nothing is purged, and what was moved is recorded, so the decision is
  reversed exactly while the recycle bin holds the other record.

  **What moves.** Every row that names the other record as an agent: the credits naming
  it, the works it is a creator of, the keys placement finds an artist by — so the next
  file carrying either key arrives under the one kept rather than minting the other again
  — the MusicBrainz lookups recorded against it, the associations it is either side of,
  what was written about it and on whose behalf, and the stars and ratings given to it.

  **Where two rows would become one.** A work both are creators of, a release both are
  associated with, a principal who starred both: the kept record's row stands, and the
  other's is removed and recorded in full, which is what undoing puts back. An
  association between the two themselves would become one relating the kept record to
  itself, and goes the same way.

  **Names.** The other record's names go into the bin with it, so each is copied onto the
  kept one: a search for the name the files gave the other still finds the artist. The
  copies are recorded and undoing removes exactly them. The kept record keeps the name it
  is shown by, which is the name the person deciding chose: a name the household gave the
  other record is copied as an automatic one, since the copy is the decision's and not
  anyone's naming of the kept record. A copy that would still outrank it — a name the
  files gave, over a shipped one — is answered by stating the kept name as the
  household's, which undoing removes too.

  **What is refused**, each with its reason, before anything moves:

    * two records each carrying an identifier in one scheme that holds one identifier to
      an agent, whose values differ: the source names them as two agents;
    * a person and a group, which no decision makes one;
    * keeping a record known only as an artist over one known to be a person or a group,
      since an agent's kind is narrowed and never widened (spec-01 §3.1), so the kept
      record could not take the other's kind and give it back;
    * recycling a record a principal is the person of, a matching source, or the
      household itself, each of which is one of a kind.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations.Annotation
  alias Pluteus.Annotations.Derivation
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.WorkCreator
  alias Pluteus.Consumption.Rating
  alias Pluteus.Consumption.Star
  alias Pluteus.Household.TrustBoundary
  alias Pluteus.Ingest.ArtistKey
  alias Pluteus.Ingest.IssuerKey
  alias Pluteus.Ingest.MusicBrainzArtist
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Matching.Registry
  alias Pluteus.Matching.SourceAgent
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo

  # spec-01 §3.1's three agent kinds.
  @agents [:artist, :person, :collective_agent]

  # What a name is chosen under for everyone: no language preferred and no person's own
  # variants, which is the household's own answer.
  @household %Profile{language: nil, assigner_id: nil}

  @doc """
  The kinds a record of an agent may be.
  """
  @spec kinds() :: [atom()]
  def kinds, do: @agents

  @doc """
  Whether a res is a record of an agent.
  """
  @spec agent?(Ecto.UUID.t()) :: boolean()
  def agent?(res_id), do: Repo.get!(Res, res_id).kind in @agents

  @doc """
  Which of the res named are records of agents, read at once. A res that does not exist
  raises, as asking `agent?/1` of it does.
  """
  @spec agents_among([Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def agents_among(res_ids) do
    kinds = Map.new(Repo.all(from r in Res, where: r.id in ^res_ids, select: {r.id, r.kind}))

    for id <- Enum.uniq(res_ids), Map.fetch!(kinds, id) in @agents, do: id
  end

  @doc """
  Why the two could not be one whichever of them were kept, or nil where nothing says so.

  What a surface offering a pair consults before raising it: a refusal that turns on
  which record is kept is answered where that is chosen, by `refused/2`.
  """
  @spec refused_either_way(Ecto.UUID.t(), Ecto.UUID.t()) :: nil | term()
  def refused_either_way(one, other) do
    identified_as_two(one, other) || kinds_differ(kind(one), kind(other))
  end

  @doc """
  Why keeping `kept` and recycling `other` is refused, or nil where it is not.
  """
  @spec refused(Ecto.UUID.t(), Ecto.UUID.t()) :: nil | term()
  def refused(kept, other) do
    refused_either_way(kept, other) || less_specific(kind(kept), kind(other)) || bound(other)
  end

  @doc """
  Moves every reference to `other` onto `kept`, recycles `other`, and answers what it
  moved, which `put_back/1` reverses.
  """
  @spec merge(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, map()} | {:error, term()}
  def merge(kept, other, principal_id, now) do
    case refused(kept, other) do
      nil -> moved(kept, other, principal_id, now)
      reason -> {:error, reason}
    end
  end

  defp moved(kept, other, principal_id, now) do
    kept_kind = kind(kept)
    other_kind = kind(other)
    shown = name_of(kept)

    {creators, creators_dropped} = creators(kept, other, kept_kind)
    {associations, associations_dropped} = associations(kept, other)
    {stars, stars_dropped} = consumption(Star, kept, other)
    {ratings, ratings_dropped} = consumption(Rating, kept, other)

    moved = %{
      "kept" => kept,
      "other" => other,
      "other_kind" => Atom.to_string(other_kind),
      "credits" => repointed(Credit, :agent_id, other, kept, agent_kind: kept_kind),
      "creators" => creators,
      "creators_dropped" => creators_dropped,
      "artist_keys" => keyed(ArtistKey, :artist_id, other, kept),
      "issuer_keys" => keyed(IssuerKey, :issuer_id, other, kept),
      "musicbrainz_artists" => keyed(MusicBrainzArtist, :agent_id, other, kept),
      "associations" => associations,
      "associations_dropped" => associations_dropped,
      "annotations_on" => repointed(Annotation, :target_id, other, kept, []),
      "annotations_for" => repointed(Annotation, :agent_id, other, kept, agent_kind: kept_kind),
      "derivations" => repointed(Derivation, :agent_id, other, kept, agent_kind: kept_kind),
      "stars" => stars,
      "stars_dropped" => stars_dropped,
      "ratings" => ratings,
      "ratings_dropped" => ratings_dropped
    }

    named = copied_names(kept, other)
    named = named ++ still_named(kept, shown)

    case Lifecycle.recycle(other, principal_id, now: now) do
      {:ok, recycling} ->
        {:ok, moved |> Map.put("named", named) |> Map.put("recycled", [recycling.id])}

      {:error, reason} ->
        {:error, {other, reason}}
    end
  end

  @doc """
  Puts back exactly what `merge/4` moved. The recycled record is restored first, by the
  caller, so everything returns to a live record.

  A row the decision moved that has since gone or changed raises, naming it: what the
  household did after deciding is not quietly undone with it.
  """
  @spec put_back(map()) :: :ok
  def put_back(%{"kept" => kept, "other" => other, "other_kind" => other_kind} = moved) do
    other_kind =
      Enum.find(@agents, &(Atom.to_string(&1) == other_kind)) ||
        raise ArgumentError, "#{inspect(other_kind)} is not a kind an agent is"

    removed!(moved["named"])

    back!(Credit, :agent_id, moved["credits"], kept, other, agent_kind: other_kind)
    back!(Annotation, :target_id, moved["annotations_on"], kept, other, [])
    back!(Annotation, :agent_id, moved["annotations_for"], kept, other, agent_kind: other_kind)
    back!(Derivation, :agent_id, moved["derivations"], kept, other, agent_kind: other_kind)

    rekeyed!(ArtistKey, :key, :artist_id, moved["artist_keys"], kept, other)
    rekeyed!(IssuerKey, :key, :issuer_id, moved["issuer_keys"], kept, other)

    rekeyed!(
      MusicBrainzArtist,
      :musicbrainz_id,
      :agent_id,
      moved["musicbrainz_artists"],
      kept,
      other
    )

    creators_back!(moved, kept, other, other_kind)
    associations_back!(moved["associations"], moved["associations_dropped"])
    consumption_back!(Star, moved["stars"], moved["stars_dropped"], kept, other)
    consumption_back!(Rating, moved["ratings"], moved["ratings_dropped"], kept, other)

    :ok
  end

  @doc """
  Every pair of agents an identical name makes one: an agent a source identifies and an
  agent known only by the name the files gave it, carrying exactly the same name, where
  one of the two can be kept (spec-05 §10). Two identified agents of one name are not
  paired, since their identifiers already say whether they are one; nor are two that are
  both known only by name, since placement keys those by name and two of one name are
  already one artist; nor two that neither keeping order could join, as a person and a
  group.
  """
  @spec shared_name_pairs() :: [{Ecto.UUID.t(), Ecto.UUID.t(), :shared_name}]
  def shared_name_pairs do
    for {left, right} <- named_alike(), keeper(left, right), do: {left, right, :shared_name}
  end

  @doc """
  The record a pair of one name keeps when joined: the identified one, or the other where
  keeping the identified one is refused, as keeping an artist over the person of one name
  is; nil where neither can be kept.
  """
  @spec keeper(Ecto.UUID.t(), Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def keeper(one, other) do
    {first, second} = if identified?(one), do: {one, other}, else: {other, one}

    cond do
      is_nil(refused(first, second)) -> first
      is_nil(refused(second, first)) -> second
      true -> nil
    end
  end

  defp identified?(res_id) do
    schemes = agent_schemes()
    Repo.exists?(from n in Nomen, where: n.res_id == ^res_id and n.scheme in ^schemes)
  end

  defp named_alike do
    schemes = agent_schemes()
    gone = from(r in RecycledRes, select: r.res_id)
    purged = from(t in Tombstone, select: t.res_id)

    identified =
      from n in Nomen, where: n.scheme in ^schemes, distinct: true, select: %{res_id: n.res_id}

    Repo.all(
      from n in Nomen,
        join: m in Nomen,
        on: m.nomen_string == n.nomen_string and n.res_id < m.res_id,
        join: a in Res,
        on: a.id == n.res_id,
        join: b in Res,
        on: b.id == m.res_id,
        left_join: ia in subquery(identified),
        on: ia.res_id == a.id,
        left_join: ib in subquery(identified),
        on: ib.res_id == b.id,
        where: is_nil(n.scheme) and is_nil(m.scheme),
        where: a.kind in ^@agents and b.kind in ^@agents,
        where: a.id not in subquery(gone) and b.id not in subquery(gone),
        where: a.id not in subquery(purged) and b.id not in subquery(purged),
        where: fragment("(? IS NULL) <> (? IS NULL)", ia.res_id, ib.res_id),
        distinct: true,
        select: {n.res_id, m.res_id}
    )
  end

  @doc """
  The schemes identifying an agent that hold one identifier to it.
  """
  @spec agent_schemes() :: [String.t()]
  def agent_schemes do
    for scheme <- Registry.schemes(),
        Registry.level(scheme) == "agent",
        not Registry.several?(scheme),
        do: scheme
  end

  # Two records each holding an identifier the source gives an agent once, with values
  # that differ, are two agents by that source's account.
  defp identified_as_two(one, other) do
    Enum.find_value(agent_schemes(), fn scheme ->
      ones = identifiers(one, scheme)
      others = identifiers(other, scheme)

      if ones != [] and others != [] and ones != others, do: {:identified_as_two, scheme}
    end)
  end

  defp identifiers(res_id, scheme) do
    Repo.all(
      from n in Nomen,
        where: n.res_id == ^res_id and n.scheme == ^scheme,
        order_by: n.nomen_string,
        select: n.nomen_string
    )
  end

  # An artist is an agent not yet known to be a person or a group, so either may be the
  # same as one; a person is never the same as a group.
  defp kinds_differ(same, same), do: nil
  defp kinds_differ(:artist, _narrowed), do: nil
  defp kinds_differ(_narrowed, :artist), do: nil
  defp kinds_differ(_one, _other), do: :kinds_differ

  defp less_specific(:artist, other) when other != :artist, do: :kept_is_less_specific
  defp less_specific(_kept, _other), do: nil

  defp bound(other) do
    cond do
      Repo.exists?(from p in Principal, where: p.person_id == ^other) ->
        :other_is_a_principal

      Repo.exists?(from s in SourceAgent, where: s.agent_id == ^other) ->
        :other_is_a_source

      Repo.exists?(from t in TrustBoundary, where: t.collective_agent_id == ^other) ->
        :other_is_the_household

      true ->
        nil
    end
  end

  defp kind(res_id) do
    case Repo.get!(Res, res_id) do
      %Res{kind: kind} when kind in @agents -> kind
      %Res{kind: kind} -> raise ArgumentError, "#{res_id} is a #{kind}, not an agent"
    end
  end

  defp name_of(res_id) do
    nomens = Map.get(Resolution.visible_many([res_id], @household), res_id, [])

    case nomens do
      [] -> nil
      nomens -> Resolution.choose(nomens, @household)
    end
  end

  # Rows naming the other record by `field`, each repointed, by identifier.
  defp repointed(schema, field, other, kept, also) do
    ids = Repo.all(from r in schema, where: field(r, ^field) == ^other, select: r.id)

    {_count, _} =
      Repo.update_all(from(r in schema, where: r.id in ^ids), set: [{field, kept} | also])

    ids
  end

  # Rows keyed by something other than an identifier, repointed and recorded by their key.
  defp keyed(schema, field, other, kept) do
    [key] = schema.__schema__(:primary_key)
    keys = Repo.all(from r in schema, where: field(r, ^field) == ^other, select: field(r, ^key))

    {_count, _} =
      Repo.update_all(from(r in schema, where: field(r, ^key) in ^keys), set: [{field, kept}])

    Enum.map(keys, &to_string/1)
  end

  defp creators(kept, other, kept_kind) do
    works = Repo.all(from c in WorkCreator, where: c.agent_id == ^other, select: c.work_id)

    already =
      Repo.all(
        from c in WorkCreator,
          where: c.agent_id == ^kept and c.work_id in ^works,
          select: c.work_id
      )

    moving = works -- already

    dropped =
      Repo.all(
        from c in WorkCreator,
          where: c.agent_id == ^other and c.work_id in ^already,
          order_by: c.work_id
      )
      |> Enum.map(fn creator ->
        %{
          "work_id" => creator.work_id,
          "inserted_at" => DateTime.to_iso8601(creator.inserted_at),
          "updated_at" => DateTime.to_iso8601(creator.updated_at)
        }
      end)

    {_count, _} =
      Repo.delete_all(
        from c in WorkCreator, where: c.agent_id == ^other and c.work_id in ^already
      )

    {_count, _} =
      Repo.update_all(
        from(c in WorkCreator, where: c.agent_id == ^other and c.work_id in ^moving),
        set: [agent_id: kept, agent_kind: kept_kind]
      )

    {moving, dropped}
  end

  # One at a time, so an association already moved is what a later one collides with.
  defp associations(kept, other) do
    rows =
      Repo.all(
        from a in Association,
          where: a.subject_id == ^other or a.object_id == ^other,
          order_by: [a.subject_id, a.object_id, a.refinement]
      )

    Enum.reduce(rows, {[], []}, fn row, {moved, dropped} ->
      to = %{
        subject_id: swap(row.subject_id, other, kept),
        object_id: swap(row.object_id, other, kept)
      }

      from_triple = triple(row)

      if to.subject_id == to.object_id or exists_triple?(to, row.refinement) do
        {1, _} = Repo.delete_all(triple_query(from_triple))
        {moved, dropped ++ [association_row(row)]}
      else
        {1, _} = Repo.update_all(triple_query(from_triple), set: Map.to_list(to))

        {moved ++
           [%{"from" => from_triple, "to" => [to.subject_id, to.object_id, row.refinement]}],
         dropped}
      end
    end)
  end

  defp swap(id, id, kept), do: kept
  defp swap(id, _other, _kept), do: id

  defp triple(row), do: [row.subject_id, row.object_id, row.refinement]

  defp triple_query([subject, object, refinement]) do
    from a in Association,
      where: a.subject_id == ^subject and a.object_id == ^object and a.refinement == ^refinement
  end

  defp exists_triple?(%{subject_id: subject, object_id: object}, refinement),
    do: Repo.exists?(triple_query([subject, object, refinement]))

  defp association_row(row) do
    %{
      "subject_id" => row.subject_id,
      "object_id" => row.object_id,
      "refinement" => row.refinement,
      "provenance" => Atom.to_string(row.provenance),
      "inserted_at" => DateTime.to_iso8601(row.inserted_at),
      "updated_at" => DateTime.to_iso8601(row.updated_at)
    }
  end

  # A star or a rating is one per principal and res: where the principal gave the kept
  # record one, theirs stands and the one given the other is recorded and removed.
  defp consumption(schema, kept, other) do
    rows = Repo.all(from r in schema, where: r.res_id == ^other)

    already =
      Repo.all(
        from r in schema,
          where: r.res_id == ^kept and r.principal_id in ^Enum.map(rows, & &1.principal_id),
          select: r.principal_id
      )

    {dropping, moving} = Enum.split_with(rows, &(&1.principal_id in already))

    {_count, _} =
      Repo.delete_all(
        from r in schema,
          where: r.res_id == ^other and r.principal_id in ^Enum.map(dropping, & &1.principal_id)
      )

    {_count, _} =
      Repo.update_all(
        from(r in schema,
          where: r.res_id == ^other and r.principal_id in ^Enum.map(moving, & &1.principal_id)
        ),
        set: [res_id: kept]
      )

    {Enum.map(moving, & &1.principal_id), Enum.map(dropping, &consumption_row/1)}
  end

  defp consumption_row(%Star{} = star) do
    %{
      "principal_id" => star.principal_id,
      "starred_at" => DateTime.to_iso8601(star.starred_at),
      "inserted_at" => DateTime.to_iso8601(star.inserted_at),
      "updated_at" => DateTime.to_iso8601(star.updated_at)
    }
  end

  defp consumption_row(%Rating{} = rating) do
    %{
      "principal_id" => rating.principal_id,
      "rating" => rating.rating,
      "inserted_at" => DateTime.to_iso8601(rating.inserted_at),
      "updated_at" => DateTime.to_iso8601(rating.updated_at)
    }
  end

  # Each of the other record's names the kept one does not already carry, copied. A name
  # the record has given up on its own is not one of them.
  #
  # The copy is the decision's rather than anyone's naming of the kept record, so a name
  # the household gave the other record is copied as an automatic one: the person deciding
  # chose the name the one agent is shown by, and the household's naming of the other is
  # kept as it was on the record it named, which undoing restores.
  defp copied_names(kept, other) do
    carried =
      Repo.all(from n in Nomen, where: n.res_id == ^kept)
      |> MapSet.new(&same_name/1)

    gone = from(r in RecycledRes, select: r.res_id)

    for nomen <-
          Repo.all(
            from n in Nomen,
              where: n.res_id == ^other and n.id not in subquery(gone),
              order_by: n.id
          ),
        same_name(nomen) not in carried do
      {:ok, copy} =
        Catalog.create_nomen(%{
          res_id: kept,
          nomen_string: nomen.nomen_string,
          scheme: nomen.scheme,
          provenance: copied(nomen.provenance),
          language: nomen.language,
          language_unknown: nomen.language_unknown,
          script: nomen.script,
          context_of_use: nomen.context_of_use,
          reference_source: nomen.reference_source,
          intended_audience: nomen.intended_audience,
          script_conversion: nomen.script_conversion,
          assigner_id: nomen.assigner_id
        })

      copy.id
    end
  end

  defp same_name(nomen), do: {nomen.nomen_string, nomen.scheme, nomen.language, nomen.assigner_id}

  defp copied(:local), do: :automatic
  defp copied(provenance) when provenance in [:automatic, :seeded], do: provenance

  # The kept record is shown by the name it was shown by; a copy now outranking it is
  # answered by stating that name as the household's.
  defp still_named(_kept, nil), do: []

  defp still_named(kept, shown) do
    case name_of(kept) do
      %Nomen{nomen_string: same} when same == shown.nomen_string ->
        []

      _another ->
        {:ok, stated} =
          Catalog.create_nomen(%{
            res_id: kept,
            nomen_string: shown.nomen_string,
            language: shown.language,
            provenance: :local
          })

        [stated.id]
    end
  end

  defp removed!(ids) do
    {count, _} = Repo.delete_all(from n in Nomen, where: n.id in ^ids)
    held!(count, ids, "names")
    {^count, _} = Repo.delete_all(from r in Res, where: r.id in ^ids and r.kind == :nomen)
  end

  defp back!(schema, field, ids, kept, other, also) do
    {count, _} =
      Repo.update_all(
        from(r in schema, where: r.id in ^ids and field(r, ^field) == ^kept),
        set: [{field, other} | also]
      )

    held!(count, ids, "#{schema.__schema__(:source)} rows")
  end

  defp rekeyed!(schema, key, field, keys, kept, other) do
    {count, _} =
      Repo.update_all(
        from(r in schema, where: field(r, ^key) in ^keys and field(r, ^field) == ^kept),
        set: [{field, other}]
      )

    held!(count, keys, "#{schema.__schema__(:source)} rows")
  end

  defp creators_back!(moved, kept, other, other_kind) do
    {count, _} =
      Repo.update_all(
        from(c in WorkCreator, where: c.agent_id == ^kept and c.work_id in ^moved["creators"]),
        set: [agent_id: other, agent_kind: other_kind]
      )

    held!(count, moved["creators"], "creators")

    rows =
      for row <- moved["creators_dropped"] do
        %{
          work_id: row["work_id"],
          agent_id: other,
          agent_kind: other_kind,
          inserted_at: at!(row["inserted_at"]),
          updated_at: at!(row["updated_at"])
        }
      end

    {_count, _} = Repo.insert_all(WorkCreator, rows)
  end

  defp associations_back!(moved, dropped) do
    for %{"from" => [subject, object, _refinement], "to" => to} <- moved do
      {1, _} = Repo.update_all(triple_query(to), set: [subject_id: subject, object_id: object])
    end

    rows =
      for row <- dropped do
        %{
          subject_id: row["subject_id"],
          object_id: row["object_id"],
          refinement: row["refinement"],
          provenance: String.to_existing_atom(row["provenance"]),
          inserted_at: at!(row["inserted_at"]),
          updated_at: at!(row["updated_at"])
        }
      end

    {_count, _} = Repo.insert_all(Association, rows)
  end

  defp consumption_back!(schema, moved, dropped, kept, other) do
    {count, _} =
      Repo.update_all(
        from(r in schema, where: r.res_id == ^kept and r.principal_id in ^moved),
        set: [res_id: other]
      )

    held!(count, moved, "#{schema.__schema__(:source)} rows")

    rows = for row <- dropped, do: restored(schema, row, other)
    {_count, _} = Repo.insert_all(schema, rows)
  end

  defp restored(Star, row, other) do
    %{
      principal_id: row["principal_id"],
      res_id: other,
      starred_at: at!(row["starred_at"]),
      inserted_at: at!(row["inserted_at"]),
      updated_at: at!(row["updated_at"])
    }
  end

  defp restored(Rating, row, other) do
    %{
      principal_id: row["principal_id"],
      res_id: other,
      rating: row["rating"],
      inserted_at: at!(row["inserted_at"]),
      updated_at: at!(row["updated_at"])
    }
  end

  defp at!(iso) do
    {:ok, at, 0} = DateTime.from_iso8601(iso)
    at
  end

  defp held!(count, recorded, what) do
    if count != length(recorded) do
      raise "a decision moved #{length(recorded)} #{what} and #{count} were still as it left them"
    end
  end
end
