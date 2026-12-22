defmodule Pluteus.Bulk do
  @moduledoc "What a person does to several holdings at once, from a selection on a browse surface."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Bulk.Change
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Listening.Corrections
  alias Pluteus.Repo
  alias Pluteus.Sets
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @doc "The editions each work is held as, in identifier order."
  @spec held([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [Ecto.UUID.t()]}
  def held(work_ids) do
    found =
      Repo.all(
        from x in Expression,
          join: e in Embodiment,
          on: e.expression_id == x.id and not e.augmentation,
          join: d in DigitalItem,
          on: d.manifestation_id == e.manifestation_id,
          where: x.work_id in ^work_ids,
          where: e.manifestation_id not in subquery(recycled()),
          where: e.manifestation_id not in subquery(purged()),
          where: d.id not in subquery(recycled()),
          where: d.id not in subquery(purged()),
          distinct: true,
          order_by: [x.work_id, e.manifestation_id],
          select: {x.work_id, e.manifestation_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(work_ids, &{&1, Map.get(found, &1, [])})
  end

  @doc "What the household knows of each work's bytes."
  @spec standing([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => map() | :checking | nil}
  def standing(work_ids) do
    assets = assets(work_ids)
    checking = assets |> Map.values() |> List.flatten() |> Assets.checking()

    Map.new(assets, fn {work, ids} ->
      if Enum.any?(ids, &MapSet.member?(checking, &1)),
        do: {work, :checking},
        else: {work, Assets.standing(ids)}
    end)
  end

  @doc "The assets each work's held editions carry."
  @spec assets([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [Ecto.UUID.t()]}
  def assets(work_ids) do
    held = held(work_ids)

    Map.new(held, fn {work, editions} ->
      {work,
       for(
         edition <- editions,
         item <- Catalog.digital_items_of(edition),
         asset <- Catalog.assets_of(item.id),
         do: asset.id
       )}
    end)
  end

  @doc "How the maker of the works given is named, by the category they share."
  @spec maker([Ecto.UUID.t(), ...]) ::
          {:ok, map()} | {:refused, :several_kinds | :unkinded | {:no_maker, String.t()}}
  def maker(work_ids) do
    categories =
      work_ids |> Enum.map(&Catalog.category_of(&1, Place.category_scheme())) |> Enum.uniq()

    case categories do
      [nil] ->
        {:refused, :unkinded}

      [category] ->
        case Surfaces.maker(category) do
          nil -> {:refused, {:no_maker, category}}
          words -> {:ok, words}
        end

      [_ | _] ->
        {:refused, :several_kinds}
    end
  end

  @doc "Who is credited in a role on each of the works given, by the names they are known by."
  @spec named([Ecto.UUID.t()], atom(), Profile.t()) :: %{Ecto.UUID.t() => [String.t()]}
  def named(work_ids, role, %Profile{} = profile) do
    credits =
      Repo.all(
        from c in Credit.in_force(),
          where: c.work_id in ^work_ids and c.role == ^role and not is_nil(c.agent_id),
          order_by: [c.work_id, c.position],
          select: {c.work_id, c.agent_id}
      )

    names = credits |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Resolution.resolve_many(profile)

    credits
    |> Enum.filter(fn {_work, agent} -> names[agent] end)
    |> Enum.group_by(&elem(&1, 0), fn {_work, agent} -> names[agent].nomen_string end)
  end

  @doc "The date each work is dated by, as stated, for those with one."
  @spec dates([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => String.t()}
  def dates(work_ids) do
    for work <- work_ids, date = Corrections.date(work), into: %{}, do: {work, date}
  end

  @doc "Raises the two works given as a pair a member proposes, between the one edition each is held as."
  @spec propose(Ecto.UUID.t(), [Ecto.UUID.t()]) ::
          {:ok, Ecto.UUID.t()}
          | {:error,
             {:holds_nothing, Ecto.UUID.t()}
             | {:several_editions, Ecto.UUID.t()}
             | {:already_decided, atom()}}
  def propose(principal_id, [_one, _other] = work_ids) do
    held = held(work_ids)

    with {:ok, [left, right]} <- editions(work_ids, held),
         {:ok, pair} <- Dedup.propose(left, right, principal_id) do
      {:ok, pair.id}
    end
  end

  defp editions(work_ids, held) do
    Enum.reduce_while(work_ids, {:ok, []}, fn work, {:ok, found} ->
      case Map.fetch!(held, work) do
        [edition] -> {:cont, {:ok, found ++ [edition]}}
        [] -> {:halt, {:error, {:holds_nothing, work}}}
        [_ | _] -> {:halt, {:error, {:several_editions, work}}}
      end
    end)
  end

  @typedoc "A change made to several works at once, with whether it can still be undone."
  @type change :: %{
          id: Ecto.UUID.t(),
          made_by: Ecto.UUID.t(),
          made_at: DateTime.t(),
          said: %{field: Corrections.field(), value: String.t()},
          works: [Ecto.UUID.t(), ...],
          standing: :undoable | {:changed_since, Ecto.UUID.t()} | {:gone, Ecto.UUID.t()}
        }

  @doc "Names who made each of the works given, replacing what the household said of each before."
  @spec name_maker(
          Ecto.UUID.t(),
          [Ecto.UUID.t(), ...],
          %{
            id: Ecto.UUID.t() | nil,
            name: String.t()
          },
          String.t()
        ) ::
          {:ok, Ecto.UUID.t()} | {:error, term()}
  def name_maker(principal_id, work_ids, agent, address) do
    {:ok, %{role: role}} = maker(work_ids)
    held = held(work_ids)

    all_or_nothing(
      principal_id,
      address,
      %{field: role, value: agent.name |> String.trim() |> String.normalize(:nfc)},
      for(work <- work_ids, do: {work, List.first(Map.fetch!(held, work)), %{role => [agent]}})
    )
  end

  @doc "Puts back what a change to several at once replaced, as the household said it before."
  @spec undo(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, [Ecto.UUID.t(), ...]}
          | {:error, :undone | {:changed_since, Ecto.UUID.t()} | {:gone, Ecto.UUID.t()}}
  def undo(principal_id, change_id) do
    Actor.as(principal_id, fn ->
      Repo.transaction(fn -> undone!(principal_id, change_id) end)
    end)
  end

  defp undone!(principal_id, change_id) do
    change = Repo.one!(from c in Change, where: c.id == ^change_id, lock: "FOR UPDATE")

    unless is_nil(change.undone_at), do: Repo.rollback(:undone)

    fields = Enum.map(change.fields, &field/1)

    case undoable(fields) do
      :undoable -> Enum.each(fields, &put_back!(principal_id, &1))
      refused -> Repo.rollback(refused)
    end

    {:ok, _undone} =
      change
      |> Change.undone_changeset(%{undone_by: principal_id, undone_at: DateTime.utc_now()})
      |> Repo.update()

    fields |> Enum.map(& &1.work) |> Enum.uniq()
  end

  defp put_back!(principal_id, %{work: work, edition: edition, field: field, before: nil}),
    do: :ok = Corrections.put_back(principal_id, work, edition, field)

  defp put_back!(principal_id, %{work: work, edition: edition, field: field, before: before}),
    do: {:ok, _fields} = Corrections.record(principal_id, work, edition, %{field => before})

  @doc "The changes made to several at once from the surface at `address` that are not undone."
  @spec made_at(String.t(), pos_integer()) :: [change()]
  def made_at(address, limit) do
    Repo.all(
      from c in Change,
        where: c.address == ^address and is_nil(c.undone_at),
        order_by: [desc: c.inserted_at, desc: c.id],
        limit: ^limit
    )
    |> Enum.map(fn change ->
      fields = Enum.map(change.fields, &field/1)

      %{
        id: change.id,
        made_by: change.made_by,
        made_at: change.inserted_at,
        said: said(change.said),
        works: fields |> Enum.map(& &1.work) |> Enum.uniq(),
        standing: undoable(fields)
      }
    end)
  end

  defp undoable(fields) do
    works = fields |> Enum.map(& &1.work) |> Enum.uniq()

    gone =
      MapSet.new(
        Repo.all(from r in RecycledRes, where: r.res_id in ^works, select: r.res_id) ++
          Repo.all(from t in Tombstone, where: t.res_id in ^works, select: t.res_id)
      )

    Enum.find_value(fields, :undoable, fn %{work: work} = field ->
      cond do
        MapSet.member?(gone, work) -> {:gone, work}
        said(field.field, work, field.edition) != field.after -> {:changed_since, work}
        true -> nil
      end
    end)
  end

  defp field(%{"work" => work, "edition" => edition, "field" => field} = kept) do
    %{
      work: work,
      edition: edition,
      field: String.to_existing_atom(field),
      before: value(Map.fetch!(kept, "before")),
      after: value(Map.fetch!(kept, "after"))
    }
  end

  defp value(nil), do: nil
  defp value(date) when is_binary(date), do: date

  defp value(agents) when is_list(agents),
    do: Enum.map(agents, fn %{"id" => id, "name" => name} -> %{id: id, name: name} end)

  defp said(%{"field" => field, "value" => value}),
    do: %{field: String.to_existing_atom(field), value: value}

  @doc "Dates each edition the works given are held as, replacing what the household said of each before."
  @spec set_date(Ecto.UUID.t(), [Ecto.UUID.t(), ...], String.t(), String.t()) ::
          {:ok, Ecto.UUID.t()} | {:error, term()}
  def set_date(principal_id, work_ids, date, address) do
    date = String.trim(date)
    held = held(work_ids)

    cond do
      not Corrections.date?(date) ->
        {:error, :not_a_date}

      unheld = Enum.find(work_ids, &(Map.fetch!(held, &1) == [])) ->
        {:error, {:holds_nothing, unheld}}

      true ->
        all_or_nothing(
          principal_id,
          address,
          %{field: :issued, value: date},
          for(
            work <- work_ids,
            edition <- Map.fetch!(held, work),
            do: {work, edition, %{issued: date}}
          )
        )
    end
  end

  defp all_or_nothing(principal_id, address, said, corrections) do
    Actor.as(principal_id, fn ->
      Repo.transaction(fn ->
        fields = Enum.flat_map(corrections, &corrected!(principal_id, &1))

        {:ok, change} =
          %{made_by: principal_id, address: address, said: said, fields: fields}
          |> Change.made_changeset()
          |> Repo.insert()

        change.id
      end)
    end)
  end

  defp corrected!(principal_id, {work, edition, changes}) do
    before = for {field, _value} <- changes, do: {field, said(field, work, edition)}

    case Corrections.record(principal_id, work, edition, changes) do
      {:ok, _fields} ->
        for {field, was} <- before do
          %{
            work: work,
            edition: edition,
            field: field,
            before: was,
            after: said(field, work, edition)
          }
        end

      {:error, refused} ->
        Repo.rollback(refused)
    end
  end

  defp said(field, work, edition), do: Corrections.household_said(field, work, edition)

  @doc "Puts the works given in a set, or in a new one named as given."
  @spec add_to_set(Ecto.UUID.t(), {:set, Ecto.UUID.t()} | {:new, String.t()}, [Ecto.UUID.t()]) ::
          {:ok, map()} | {:error, term()}
  def add_to_set(principal_id, {:set, set_id}, work_ids),
    do: Sets.add(principal_id, set_id, work_ids)

  def add_to_set(principal_id, {:new, name}, work_ids) do
    with {:ok, set} <- Sets.make(principal_id, name, work_ids) do
      {:ok, %{set: set, added: work_ids, already: []}}
    end
  end

  @doc "Checks the bytes of every file the works given are held in, now."
  @spec verify([Ecto.UUID.t()]) :: non_neg_integer()
  def verify(work_ids) do
    ids = work_ids |> assets() |> Map.values() |> List.flatten()
    :ok = Assets.check_now(ids)
    length(ids)
  end

  defp recycled, do: from(r in RecycledRes, select: r.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)
end
