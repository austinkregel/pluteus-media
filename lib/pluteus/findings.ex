defmodule Pluteus.Findings do
  @moduledoc "Findings gathered by the cause they share, and what a person does about them together."

  import Ecto.Query

  alias Pluteus.Browse.Search
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Findings.Causes
  alias Pluteus.Findings.Group
  alias Pluteus.Findings.Registry
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Repo

  @largest 5
  @limit 50

  @causes Map.new(
            ~w(format extension picture_of_a_book picture_of_no_book series folder library inbox
               scheme joined stage corpus kind unread)a,
            &{Atom.to_string(&1), &1}
          )

  @typedoc "One kind: its title, how many of its findings there are, in how many groups, and the largest."
  @type kind :: %{
          kind: String.t(),
          title: String.t(),
          count: pos_integer(),
          groups: pos_integer(),
          largest: Group.t()
        }

  @typedoc "One section: its kinds that have findings, most first."
  @type section :: %{
          name: String.t(),
          title: String.t(),
          count: pos_integer(),
          kinds: [kind()]
        }

  @typedoc "Every section that has findings, and the largest groups of any kind."
  @type overview :: %{count: non_neg_integer(), sections: [section()], largest: [Group.t()]}

  @typedoc "A finding and the library, folder and name of its file, each nil where it has none."
  @type row :: %{
          finding: Finding.t(),
          library: String.t() | nil,
          folder: String.t() | nil,
          file: String.t() | nil
        }

  @typedoc "What an act is on: one group, a whole kind, or the findings named."
  @type target ::
          {:group, String.t(), String.t()} | {:kind, String.t()} | {:findings, [Ecto.UUID.t()]}

  @doc "Every section, its kinds and their largest groups, and the largest groups across all kinds."
  @spec overview(Profile.t(), state: Finding.state(), largest: pos_integer()) :: overview()
  def overview(%Profile{} = profile, opts \\ []) do
    state = Keyword.get(opts, :state, :open)
    grouped = FindingWords.kinds() |> Causes.of(state) |> grouped()
    largest = Enum.take(grouped, Keyword.get(opts, :largest, @largest))
    by_kind = Enum.group_by(grouped, & &1.kind)
    named = named(largest ++ for({_kind, [first | _rest]} <- by_kind, do: first), profile)

    sections =
      for section <- Registry.sections(),
          kinds = kinds(section, by_kind, named),
          kinds != [] do
        %{
          name: section.name,
          title: section.title,
          count: Enum.sum_by(kinds, & &1.count),
          kinds: kinds
        }
      end

    %{
      count: Enum.sum_by(grouped, & &1.count),
      sections: sections,
      largest: Enum.map(largest, &group(&1, named))
    }
  end

  defp kinds(section, by_kind, named) do
    kinds =
      for {kind, _grouping} <- section.kinds, [largest | _rest] = held <- [by_kind[kind]] do
        %{
          kind: kind,
          title: title(kind),
          count: Enum.sum_by(held, & &1.count),
          groups: length(held),
          largest: group(largest, named)
        }
      end

    Enum.sort_by(kinds, &{-&1.count, &1.kind})
  end

  @doc "The groups of one kind in a state, largest first."
  @spec groups(String.t(), Profile.t(), state: Finding.state()) :: [Group.t()]
  def groups(kind, %Profile{} = profile, opts \\ []) do
    [known!(kind)]
    |> Causes.of(Keyword.get(opts, :state, :open))
    |> grouped()
    |> named_groups(profile)
  end

  @doc "One group of a kind in a state, or nil where nothing in that state is in it."
  @spec group(String.t(), String.t(), Profile.t(), keyword()) :: Group.t() | nil
  def group(kind, key, %Profile{} = profile, opts \\ []) do
    kind |> members(key, opts) |> grouped() |> named_groups(profile) |> List.first()
  end

  @doc "What is set aside, by group and by when and by whom, latest first."
  @spec groups_set_aside(Profile.t()) :: [Group.t()]
  def groups_set_aside(%Profile{} = profile) do
    from(c in subquery(Causes.of(FindingWords.kinds(), :set_aside)),
      group_by: [c.set_aside_at, c.set_aside_by],
      select: %{set_aside_at: c.set_aside_at, set_aside_by: c.set_aside_by}
    )
    |> counted()
    |> Repo.all()
    |> Enum.sort_by(&{-DateTime.to_unix(&1.set_aside_at, :microsecond), -&1.count, &1.key})
    |> named_groups(profile)
  end

  @doc "How many findings are open, set aside and cleared."
  @spec counts() :: %{Finding.state() => non_neg_integer()}
  def counts do
    Repo.one(
      from f in Finding,
        select: %{
          open: filter(count(f.id), is_nil(f.cleared_at) and is_nil(f.set_aside_at)),
          set_aside: filter(count(f.id), is_nil(f.cleared_at) and not is_nil(f.set_aside_at)),
          cleared: filter(count(f.id), not is_nil(f.cleared_at))
        }
    )
  end

  @doc "One page of a group's findings by where their files are, and the cursor of the next."
  @spec page(String.t(), String.t(), keyword()) :: %{rows: [row()], next: String.t() | nil}
  def page(kind, key, opts \\ []), do: kind |> members(key, opts) |> paged(opts)

  @doc "One page of the findings a title, file or folder reaches, how many there are, and the cursor of the next."
  @spec search(String.t(), Profile.t(), keyword()) ::
          %{rows: [row()], next: String.t() | nil, count: non_neg_integer()}
  def search(term, %Profile{} = profile, opts \\ []) do
    titled =
      from d in DigitalItem,
        join: e in Embodiment,
        on: e.manifestation_id == d.manifestation_id and not e.augmentation,
        join: x in Expression,
        on: x.id == e.expression_id,
        where: x.work_id in subquery(Search.works(term, profile)),
        select: d.id

    placed =
      from l in subquery(Causes.located(Finding, Keyword.get(opts, :state, :open))),
        select_merge: %{
          place: fragment("coalesce(?, '') || '/' || coalesce(?, '')", l.root, l.path)
        }

    found =
      from l in subquery(placed),
        where: ilike(l.place, ^Search.pattern(term)) or l.item in subquery(titled)

    found |> paged(opts) |> Map.put(:count, Repo.aggregate(found, :count))
  end

  @doc "One page of what is cleared, latest first, and the cursor of the next."
  @spec cleared(keyword()) :: %{rows: [row()], next: String.t() | nil}
  def cleared(opts \\ []) do
    limit = Keyword.get(opts, :limit, @limit)

    shown =
      Finding
      |> Finding.in_state(:cleared)
      |> cleared_before(opts[:after])
      |> order_by([f], desc: f.cleared_at, desc: f.id)
      |> limit(^(limit + 1))
      |> select([f], f.id)

    lines =
      Repo.all(
        from l in subquery(
               Causes.located(from(f in Finding, where: f.id in subquery(shown)), :cleared)
             ),
             join: f in Finding,
             on: f.id == l.id,
             order_by: [desc: f.cleared_at, desc: f.id],
             select: %{finding: f, library: l.root, path: l.path}
      )

    {shown, further} = Enum.split(lines, limit)

    %{
      rows: Enum.map(shown, &row/1),
      next: if(further != [], do: cleared_cursor(List.last(shown)))
    }
  end

  defp cleared_before(findings, nil), do: findings

  defp cleared_before(findings, cursor) do
    [cleared_at, id] = cursor |> Base.url_decode64!(padding: false) |> Jason.decode!()
    {:ok, cleared_at, 0} = DateTime.from_iso8601(cleared_at)

    from f in findings,
      where:
        fragment(
          "(?, ?) < (?, ?)",
          f.cleared_at,
          f.id,
          type(^cleared_at, f.cleared_at),
          type(^id, Ecto.UUID)
        )
  end

  defp cleared_cursor(%{finding: %Finding{cleared_at: cleared_at, id: id}}),
    do: [cleared_at, id] |> Jason.encode!() |> Base.url_encode64(padding: false)

  @doc "The identifiers of every open finding of a target, those in `except` left out."
  @spec ids(target(), except: [Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def ids(target, opts \\ []),
    do: Repo.all(from f in targeted(target, :open, opts), order_by: f.id, select: f.id)

  @doc "Accepts a target's open findings as they are, for the person asking, and counts them."
  @spec set_aside(target(), Ecto.UUID.t(), keyword()) :: non_neg_integer()
  def set_aside(target, principal_id, opts \\ []) do
    now = now(opts)

    target
    |> targeted(:open, opts)
    |> write(
      set_aside_at: now,
      set_aside_by: principal_id,
      reopened_at: nil,
      reopened_by: nil,
      updated_at: now
    )
  end

  @doc "Opens a target's findings that are set aside, for the person asking, and counts them."
  @spec reopen(target(), Ecto.UUID.t(), keyword()) :: non_neg_integer()
  def reopen(target, principal_id, opts \\ []) do
    now = now(opts)

    target
    |> targeted(:set_aside, opts)
    |> write(
      set_aside_at: nil,
      set_aside_by: nil,
      reopened_at: now,
      reopened_by: principal_id,
      updated_at: now
    )
  end

  @doc "Clears a target's open findings, asking for their subjects to be tried again, and counts them."
  @spec try_again(target(), Ecto.UUID.t(), keyword()) :: non_neg_integer()
  def try_again(target, principal_id, opts \\ []) do
    now = now(opts)
    findings = targeted(target, :open, opts)

    {:ok, count} =
      Repo.transaction(fn ->
        {count, cleared} =
          Repo.update_all(from(f in findings, select: {f.stage, f.acquisition_id}),
            set: [cleared_at: now, cleared_by: principal_id, updated_at: now]
          )

        :ok = PlayThrough.play_again(for {:play, recording} <- cleared, do: recording)
        count
      end)

    count
  end

  defp now(opts), do: Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

  defp write(findings, values) do
    {count, _} = Repo.update_all(findings, set: values)
    count
  end

  defp targeted(target, state, opts) do
    findings = target |> named_by(state, opts) |> Finding.in_state(state)
    from f in findings, where: f.id not in ^Keyword.get(opts, :except, [])
  end

  defp named_by({:findings, ids}, _state, _opts), do: from(f in Finding, where: f.id in ^ids)

  defp named_by({:kind, kind}, _state, _opts) do
    kind = known!(kind)
    from f in Finding, where: f.kind == ^kind
  end

  defp named_by({:group, kind, key}, state, opts) do
    members = members(kind, key, Keyword.put(opts, :state, state))
    from f in Finding, where: f.id in subquery(from m in members, select: m.id)
  end

  defp members(kind, key, opts) do
    members =
      from c in subquery(Causes.of([known!(kind)], Keyword.get(opts, :state, :open))),
        where: c.key == ^key

    case opts[:set_aside_at] do
      nil -> members
      moment -> from c in members, where: c.set_aside_at == ^moment
    end
  end

  defp grouped(caused) do
    from(c in subquery(caused), select: %{})
    |> counted()
    |> Repo.all()
    |> Enum.sort_by(&{-&1.count, &1.kind, &1.key})
  end

  defp counted(caused) do
    from c in caused,
      group_by: [c.kind, c.key, c.cause, c.value],
      select_merge: %{
        kind: c.kind,
        key: c.key,
        cause: c.cause,
        value: c.value,
        count: count(c.id),
        folders: count(c.folder, :distinct),
        seasons: count(c.season, :distinct),
        libraries:
          type(
            fragment(
              "coalesce(array_agg(DISTINCT ?) FILTER (WHERE ? IS NOT NULL), '{}')",
              c.root,
              c.root
            ),
            {:array, :string}
          ),
        inbox: fragment("bool_or(?)", c.inbox),
        series: min(c.series),
        first_at: min(c.recorded_at),
        last_at: max(c.recorded_at)
      }
  end

  defp named_groups(grouped, profile) do
    named = named(grouped, profile)
    Enum.map(grouped, &group(&1, named))
  end

  defp named(grouped, profile) do
    case for(%{series: series} when series != nil <- grouped, uniq: true, do: series) do
      [] -> %{}
      series -> Resolution.resolve_many(series, profile)
    end
  end

  defp group(counted, named) do
    cause = Map.fetch!(@causes, counted.cause)

    struct!(
      Group,
      counted
      |> Map.drop([:value, :series])
      |> Map.merge(%{cause: cause, name: name(cause, counted, named)})
    )
  end

  defp name(:series, %{series: series, value: value}, named) do
    case named do
      %{^series => nomen} -> nomen.nomen_string
      _unnamed -> value
    end
  end

  defp name(:folder, %{value: folder}, _named), do: String.replace(folder, "/", ", ")
  defp name(:extension, %{value: extension}, _named), do: String.upcase(extension)
  defp name(:scheme, %{value: scheme}, _named), do: Registry.scheme!(scheme)
  defp name(:joined, %{value: joined}, _named), do: Registry.joined!(joined)
  defp name(:corpus, %{value: corpus}, _named), do: Matching.name!(corpus)
  defp name(:kind, %{value: kind}, _named), do: title(kind)

  defp name(:stage, %{value: stage}, _named),
    do: stage |> String.to_existing_atom() |> FindingWords.step()

  defp name(cause, %{value: value}, _named) when cause in [:format, :library], do: value
  defp name(cause, _counted, _named), do: cause |> Atom.to_string() |> Registry.cause!()

  defp title(kind), do: kind |> FindingWords.kind!() |> Map.fetch!("title")

  defp known!(kind) do
    _said = FindingWords.kind!(kind)
    kind
  end

  defp paged(listed, opts) do
    limit = Keyword.get(opts, :limit, @limit)

    lines =
      Repo.all(
        from l in subquery(after_cursor(listed, opts[:after])),
          join: f in Finding,
          on: f.id == l.id,
          order_by: [l.place, l.id],
          limit: ^(limit + 1),
          select: %{finding: f, library: l.root, path: l.path, place: l.place}
      )

    {shown, further} = Enum.split(lines, limit)

    %{rows: Enum.map(shown, &row/1), next: if(further != [], do: cursor(List.last(shown)))}
  end

  defp row(%{finding: finding, library: library, path: path}) do
    %{
      finding: finding,
      library: library,
      folder: path && Path.dirname(path),
      file: path && Path.basename(path)
    }
  end

  defp after_cursor(listed, nil), do: listed

  defp after_cursor(listed, cursor) do
    [place, id] = cursor |> Base.url_decode64!(padding: false) |> Jason.decode!()

    from l in listed,
      where: fragment("(?, ?) > (?, ?)", l.place, l.id, ^place, type(^id, Ecto.UUID))
  end

  defp cursor(%{place: place, finding: %Finding{id: id}}),
    do: [place, id] |> Jason.encode!() |> Base.url_encode64(padding: false)
end
