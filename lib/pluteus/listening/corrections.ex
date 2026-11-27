defmodule Pluteus.Listening.Corrections do
  @moduledoc """
  What the household says a reading is where its files' tags say otherwise ([spec-10]
  §15.1, §15.4).

  A reading's name, who wrote it, who read it, who published it and when are read from its
  files' tags at placement, with automatic provenance. A correction is recorded beside
  them with local provenance and outranks them wherever they are read (spec-01 §7.5,
  spec-04 §6.2). The tags' values stay, so putting a field back withdraws the household's
  value and leaves theirs in force, and a correction that says what the tags say records
  nothing beside them.

  A correction carries no assigner, because a correction is everyone's (spec-01 §7.3);
  who made it is the change feed's record, as for every catalog write.

  The five fields are `:name`, `:author`, `:narrator`, `:issuer` and `:issued`. The people
  and the publisher are each a list of agents, `%{id: id, name: name}`, where an agent
  with no identifier is one the household names for the first time and is created by the
  rule placement creates one by: two credits of one name are one artist, and two
  publishers of one name one collective agent.

  `:artist` and `:album_artist` are recorded the same way as `:author`, on the work, for
  music, where who performs a recording or a release is who made it. Neither is among the
  fields a reading's correction offers.
  """

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Pluteus.Actor
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.WorkCreator
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.TimeSpanKey
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo

  @fields [:name, :author, :narrator, :issuer, :issued]
  # Who performs it is said of music, by the selection a person names a maker for, and is
  # recorded as the author is: on the work, beside what the tags credited.
  @recorded @fields ++ [:artist, :album_artist]
  # The roles a list of people is said in, and of them the ones that make the work's
  # creators.
  @people [:author, :narrator, :artist, :album_artist]
  @makers [:author, :artist, :album_artist]
  @credited_kinds [:person, :collective_agent, :artist]
  @issuer_kinds [:collective_agent]

  @typedoc "One of the five things a reading's correction may say, or who performs music."
  @type field :: :name | :author | :narrator | :issuer | :issued | :artist | :album_artist

  @typedoc "An agent a correction names: one already known, or a name nobody is known by."
  @type agent :: %{id: Ecto.UUID.t() | nil, name: String.t()}

  @doc """
  The fields a correction may say, in the order a reading's line says them.
  """
  @spec fields() :: [field()]
  def fields, do: @fields

  @doc """
  The fields the household has corrected, each with when it last did.
  """
  @spec corrected(Ecto.UUID.t(), Ecto.UUID.t()) :: %{field() => DateTime.t()}
  def corrected(work_id, borne) do
    expression = expression_of(work_id, borne)

    [
      name: last(Catalog.household_names(work_id)),
      author: last(own_credits(%{work_id: work_id}, :author)),
      narrator: last(own_credits(%{expression_id: expression}, :narrator)),
      issuer: last(own_associations(borne, issued_by())),
      issued: last(own_associations(borne, dated()))
    ]
    |> Enum.reject(fn {_field, at} -> is_nil(at) end)
    |> Map.new()
  end

  @doc """
  The date a reading is dated by, as stated: the earliest in force on any of the work's
  manifestations, or nil where nothing dates it.
  """
  @spec date(Ecto.UUID.t()) :: String.t() | nil
  def date(work_id) do
    Repo.one(
      from d in subquery(Entries.dates()),
        where: d.res_id == ^work_id,
        select: min(d.value)
    )
  end

  @doc """
  Records the fields given, each replacing whatever the household said of it before.

  Only fields a person changed are given. A list of people or of publishers emptied, a
  name that says nothing and a date in no form a date is stated in are refused, field by
  field, and nothing is written while any is.
  """
  @spec record(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), %{field() => term()}) ::
          {:ok, [field()]} | {:error, %{field() => String.t()}}
  def record(principal_id, work_id, borne, changes) do
    changes = Map.new(changes, fn {field, value} -> {field, said(field, value)} end)

    fields = Enum.filter(@recorded, &Map.has_key?(changes, &1))

    case refusals(changes) do
      refused when refused != %{} ->
        {:error, refused}

      _none ->
        write = fn -> written(fields, changes, principal_id, work_id, borne) end
        :ok = as_one_write(principal_id, write)
        {:ok, fields}
    end
  end

  # Who made the work follows who is credited on it, so it is brought into line once the
  # credits are written, whichever fields were.
  defp written(fields, changes, principal_id, work_id, borne) do
    for field <- fields, do: write(field, changes[field], principal_id, work_id, borne)

    Credits.creators_in_force(work_id)
  end

  @doc """
  What the household says of one field, in the form `record/4` takes it, or nil where it
  says nothing and the tags' value is in force: a date as stated, or the agents in the
  order they are credited, each by the name the household credited it under.

  What a change that replaces it would put back, so undoing one is recording this again,
  or withdrawing where it is nil.
  """
  @spec household_said(field(), Ecto.UUID.t(), Ecto.UUID.t() | nil) :: term() | nil
  def household_said(:issued, _work_id, borne) do
    spans = for a <- own_associations(borne, dated()), do: a.object_id

    case Repo.all(from k in TimeSpanKey, where: k.time_span_id in ^spans, select: k.key) do
      [] -> nil
      [date] -> date
    end
  end

  def household_said(role, work_id, borne) when role in @people do
    case role |> credited(work_id, borne) |> own_credits(role) |> Enum.sort_by(& &1.position) do
      [] -> nil
      credits -> for c <- credits, do: %{id: c.agent_id, name: c.name}
    end
  end

  @doc """
  Withdraws what the household said of one field, leaving what the tags say in force.
  """
  @spec put_back(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), field()) :: :ok
  def put_back(principal_id, work_id, borne, field) when field in @recorded do
    as_one_write(principal_id, fn ->
      :ok = withdraw(field, principal_id, work_id, borne)
      Credits.creators_in_force(work_id)
    end)
  end

  # Attributed to the principal, as every catalog write is, and all of it or none of it.
  defp as_one_write(principal_id, write) do
    Actor.as(principal_id, fn ->
      {:ok, :ok} = Repo.transaction(write)
      :ok
    end)
  end

  @doc """
  The agents already known whose names contain `term`, for a field naming people or a
  publisher: each with the name this profile knows it by and how many holdings here it
  is credited on or published.

  Those with the most holdings come first, then by name. A term of nothing finds nothing.
  """
  @spec known(:credited | :issuer, String.t(), Profile.t()) :: [
          %{id: Ecto.UUID.t(), name: String.t(), holdings: non_neg_integer()}
        ]
  def known(kind, term, %Profile{} = profile) do
    case String.trim(term) do
      "" -> []
      term -> found(kind, term, profile)
    end
  end

  @doc """
  The date forms a reading may be dated in: a year, a year and month, or a day.
  """
  @spec date?(String.t()) :: boolean()
  def date?(<<year::binary-size(4)>>), do: digits?(year)

  def date?(<<year::binary-size(4), "-", month::binary-size(2)>>),
    do: digits?(year) and digits?(month) and String.to_integer(month) in 1..12

  def date?(<<_::binary-size(10)>> = stated), do: match?({:ok, _}, Date.from_iso8601(stated))
  def date?(_stated), do: false

  # --- What a correction says -----------------------------------------------------

  defp said(:name, name), do: name |> String.trim() |> String.normalize(:nfc)
  defp said(:issued, date), do: String.trim(date)

  defp said(field, agents) when field in [:issuer | @people] do
    for agent <- agents do
      %{id: agent.id, name: agent.name |> String.trim() |> String.normalize(:nfc)}
    end
  end

  defp refusals(changes) do
    changes
    |> Enum.flat_map(fn {field, value} ->
      case refusal(field, value) do
        nil -> []
        said -> [{field, said}]
      end
    end)
    |> Map.new()
  end

  defp refusal(:name, ""), do: "A name has to say something."
  defp refusal(:name, _said), do: nil
  defp refusal(:author, []), do: "Name somebody who wrote it, or leave it as it is."
  defp refusal(:narrator, []), do: "Name somebody who read it, or leave it as it is."
  defp refusal(:issuer, []), do: "Name who published it, or leave it as it is."

  defp refusal(role, []) when role in [:artist, :album_artist],
    do: "Name who performs it, or leave it as it is."

  defp refusal(field, [_ | _]) when field in [:issuer | @people], do: nil

  defp refusal(:issued, date) do
    unless date?(date), do: "Write the date as a year, a month or a day, such as 1987-06-14."
  end

  # --- Writing --------------------------------------------------------------------

  defp write(:name, name, principal_id, work_id, borne) do
    if name in automatic_names(work_id),
      do: withdraw(:name, principal_id, work_id, borne),
      else: {:ok, _} = Catalog.name_for_household(work_id, name, principal_id)

    :ok
  end

  defp write(role, agents, principal_id, work_id, borne) when role in @people do
    withdraw(role, principal_id, work_id, borne)
    subject = credited(role, work_id, borne)
    agents = Enum.map(agents, &credited_agent!/1)

    unless Enum.map(agents, fn {agent, _name} -> agent.id end) ==
             automatic_credits(subject, role) do
      agents
      |> Enum.with_index(1)
      |> Enum.each(fn {{agent, name}, position} ->
        {:ok, _} =
          %Credit{}
          |> Credit.changeset(
            Map.merge(subject, %{
              role: role,
              position: position,
              name: name,
              agent_id: agent.id,
              agent_kind: agent.kind,
              provenance: :local
            })
          )
          |> Repo.insert()
      end)
    end

    :ok
  end

  defp write(:issuer, agents, principal_id, work_id, borne) do
    withdraw(:issuer, principal_id, work_id, borne)
    issuers = Enum.map(agents, &issuer!/1)

    unless issuers == automatic_associations(borne, issued_by()) do
      for issuer <- issuers do
        {:ok, _} = Catalog.associate(borne, issuer, issued_by(), :local)
      end
    end

    :ok
  end

  defp write(:issued, date, principal_id, work_id, borne) do
    withdraw(:issued, principal_id, work_id, borne)
    span = Place.time_span_for(date)

    unless span in automatic_associations(borne, dated()) do
      {:ok, _} = Catalog.associate(borne, span, dated(), :local)
    end

    :ok
  end

  # A name is a res of its own, so a withdrawn one goes to the bin with the rest of what
  # the household removed, from where it can be restored. Credits and associations are
  # relations and are deleted; the tags' own are untouched either way.
  defp withdraw(:name, principal_id, work_id, _borne),
    do: Catalog.withdraw_household_names(work_id, principal_id)

  # A withdrawn author or artist takes with it the creator relation its credit made,
  # which `Credits.creators_in_force/1` makes again for any agent still credited.
  defp withdraw(role, _principal_id, work_id, borne) when role in @people do
    subject = credited(role, work_id, borne)
    withdrawn = own_credits(subject, role)
    ids = Enum.map(withdrawn, & &1.id)
    {_count, _} = Repo.delete_all(from c in Credit, where: c.id in ^ids)

    if role in @makers do
      agents = Enum.map(withdrawn, & &1.agent_id)

      {_count, _} =
        Repo.delete_all(
          from w in WorkCreator, where: w.work_id == ^work_id and w.agent_id in ^agents
        )
    end

    :ok
  end

  defp withdraw(:issuer, _principal_id, _work_id, borne), do: unassociate(borne, issued_by())
  defp withdraw(:issued, _principal_id, _work_id, borne), do: unassociate(borne, dated())

  defp unassociate(borne, refinement) do
    {_count, _} =
      Repo.delete_all(
        from a in Association,
          where: a.subject_id == ^borne and a.refinement == ^refinement,
          where: a.provenance == :local
      )

    :ok
  end

  # An agent the household chose is one of the kinds the field credits; one it named is
  # found or made by placement's own rule, named as the household named it.
  defp credited_agent!(%{id: nil, name: name}) do
    artist = Credits.artist_for(name, nil, :local)
    {artist, name}
  end

  defp credited_agent!(%{id: id, name: name}) do
    {agent!(id, @credited_kinds), name}
  end

  defp issuer!(%{id: nil, name: name}), do: Place.issuer_for(name, :local)
  defp issuer!(%{id: id}), do: agent!(id, @issuer_kinds).id

  defp agent!(id, kinds) do
    %Res{kind: kind} = agent = Repo.get!(Res, id)

    unless kind in kinds do
      raise ArgumentError, "#{id} is a #{kind}, which this field does not name"
    end

    agent
  end

  # --- What is held ---------------------------------------------------------------

  # The author is credited on the work and the narrator on the reading of it (spec-04
  # §6.9), which is the expression the borne manifestation embodies as its content.
  defp credited(role, work_id, _borne) when role in @makers, do: %{work_id: work_id}
  defp credited(:narrator, work_id, borne), do: %{expression_id: expression_of(work_id, borne)}

  defp expression_of(work_id, borne) do
    Repo.one!(
      from x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        where: e.manifestation_id == ^borne and x.work_id == ^work_id and not e.augmentation,
        order_by: x.id,
        limit: 1,
        select: x.id
    )
  end

  defp automatic_names(work_id) do
    Repo.all(
      from n in Nomen,
        where: n.res_id == ^work_id and n.provenance == :automatic and is_nil(n.scheme),
        select: n.nomen_string
    )
  end

  defp own_credits(%{work_id: work_id}, role),
    do:
      Repo.all(
        from c in Credit,
          where: c.work_id == ^work_id and c.role == ^role and c.provenance == :local
      )

  defp own_credits(%{expression_id: expression_id}, role),
    do:
      Repo.all(
        from c in Credit,
          where: c.expression_id == ^expression_id and c.role == ^role and c.provenance == :local
      )

  defp automatic_credits(subject, role) do
    [{column, id}] = Map.to_list(subject)

    Repo.all(
      from c in Credit,
        where: field(c, ^column) == ^id and c.role == ^role and c.provenance == :automatic,
        order_by: c.position,
        select: c.agent_id
    )
  end

  defp own_associations(borne, refinement) do
    Repo.all(
      from a in Association,
        where: a.subject_id == ^borne and a.refinement == ^refinement and a.provenance == :local
    )
  end

  defp automatic_associations(borne, refinement) do
    Repo.all(
      from a in Association,
        where: a.subject_id == ^borne and a.refinement == ^refinement,
        where: a.provenance == :automatic,
        order_by: [asc: a.inserted_at, asc: a.object_id],
        select: a.object_id
    )
  end

  defp last([]), do: nil
  defp last(rows), do: rows |> Enum.map(& &1.inserted_at) |> Enum.max(DateTime)

  defp issued_by, do: Refinements.name!("issued-by")
  defp dated, do: Refinements.name!("time-of-publication-or-manufacture")

  defp digits?(text), do: text =~ ~r/\A\d+\z/

  # --- Finding who is known -------------------------------------------------------

  defp found(kind, term, profile) do
    escaped = String.replace(term, ["\\", "%", "_"], &("\\" <> &1))

    ids =
      from(n in Nomen,
        join: r in Res,
        on: r.id == n.res_id,
        where: r.kind in ^kinds(kind),
        where: ilike(n.nomen_string, ^("%" <> escaped <> "%")),
        where: n.res_id not in subquery(from b in RecycledRes, select: b.res_id),
        where: n.res_id not in subquery(from t in Tombstone, select: t.res_id),
        distinct: true,
        select: n.res_id
      )
      |> Resolution.assigned_for(profile)
      |> Repo.all()

    counts = holdings(kind, ids)
    names = Resolution.resolve_many(ids, profile)

    ids
    |> Enum.filter(&names[&1])
    |> Enum.map(&%{id: &1, name: names[&1].nomen_string, holdings: Map.get(counts, &1, 0)})
    |> Enum.sort_by(&{-&1.holdings, String.downcase(&1.name), &1.id})
    |> Enum.take(5)
  end

  defp kinds(:credited), do: @credited_kinds
  defp kinds(:issuer), do: @issuer_kinds

  defp holdings(:credited, ids) do
    Map.new(
      Repo.all(
        from c in Credit.in_force(),
          where: c.agent_id in ^ids,
          group_by: c.agent_id,
          select:
            {c.agent_id, fragment("count(distinct coalesce(?, ?))", c.work_id, c.expression_id)}
      )
    )
  end

  defp holdings(:issuer, ids) do
    refinement = issued_by()

    Map.new(
      Repo.all(
        from a in Association.in_force(),
          where: a.object_id in ^ids and a.refinement == ^refinement,
          group_by: a.object_id,
          select: {a.object_id, count(a.subject_id, :distinct)}
      )
    )
  end
end
