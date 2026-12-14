defmodule Pluteus.Representation.ComposedName do
  @moduledoc """
  What a surface shows for a res that resolution returns no displayable name for
  ([spec-10] §6.3).

  spec-01 §4.1 makes the primary identifier a nomen and §7.4 forbids falling back
  to it, so a res whose only nomen is that identifier-nomen, or whose nomens the
  profile excludes, satisfies LRM-R13 and still has nothing to show. Every reified
  address and every annotation is in that position by construction (spec-01 §6.1),
  and those outnumber every other row class.

  The name is composed from what the res is related to and from its kind:

      A photograph, at Bridgeport, with Eleanor and Thomas, in July 2009.

  **Its terminal is a noun for the res's kind**, which is always available because
  kind is a non-null property of every res. The clauses before it are omitted as
  their relations are absent, so the composition degrades rather than failing.

  A composed name is not a nomen. It is never written to the catalog, and it never
  appears among the nomens a representation carries. It is also the accessible name
  for the same res, so one string serves both.

  §8.5 forbids the model's own vocabulary as a label, so the nouns here say what a
  person would say. §7 asks that the interface's own words follow the requesting
  principal's language where a translation exists; that is the interface's to do,
  and these are the words it translates.
  """

  alias Pluteus.Annotations.Annotation
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.WorkCreator
  alias Pluteus.Repo

  import Ecto.Query, only: [from: 2]

  # spec-04 §6.3's categories, said the way a person says them.
  @category_nouns %{
    "album" => "a release",
    "music_recording" => "a recording",
    "audiobook" => "an audiobook",
    "podcast_episode" => "a podcast episode",
    "film" => "a film",
    "television_episode" => "an episode",
    "home_video" => "a home video",
    "photograph" => "a photograph",
    "scan" => "a scan",
    "document" => "a document",
    "ebook" => "an ebook",
    "comic_issue" => "a comic issue",
    "video_game" => "a game",
    "cover_art" => "a cover",
    "lyrics" => "a lyric file",
    "subtitles" => "a subtitle track",
    "cue_sheet" => "a cue sheet",
    "playlist" => "a playlist",
    "log" => "a log",
    "description" => "a description",
    "metadata" => "a metadata file"
  }

  # Every kind a res may take. The five structural entities share one noun,
  # because §8.5 forbids the words that would tell them apart and a person does
  # not draw the distinction anyway.
  @kind_nouns %{
    res: "a thing",
    work: "a holding",
    expression: "a holding",
    manifestation: "a holding",
    item: "a holding",
    digital_item: "a holding",
    asset: "a file",
    person: "a person",
    collective_agent: "a group",
    artist: "an artist",
    nomen: "a name",
    place: "a place",
    time_span: "a period of time",
    address: "a region",
    annotation: "a note"
  }

  @doc """
  A composed name for each of the given res, keyed by identifier.

  What each res belongs to, what that is, and the agents it is related to are each read
  for all of them at once, so composing a page of them costs a bounded number of queries
  however many there are.
  """
  @spec for_many([Res.t()], Profile.t()) :: %{Ecto.UUID.t() => String.t()}
  def for_many([], _profile), do: %{}

  def for_many(res_list, %Profile{} = profile) do
    targets = targets_of(res_list)
    works = works_of(res_list, targets)
    categories = res_list |> Enum.map(&(works[&1.id] || &1.id)) |> Entries.categories_of()
    agents = agents_of(works)

    named =
      Resolution.resolve_many(
        Enum.uniq(List.flatten(Map.values(agents)) ++ Map.values(targets)),
        profile
      )

    Map.new(res_list, fn res ->
      category = categories[works[res.id] || res.id]
      {res.id, compose(res, category, Map.get(agents, res.id, []), targets[res.id], named)}
    end)
  end

  @doc """
  A composed name for one res.
  """
  @spec for_one(Res.t(), Profile.t()) :: String.t()
  def for_one(%Res{} = res, %Profile{} = profile),
    do: Map.fetch!(for_many([res], profile), res.id)

  @doc """
  The noun a res's kind is said by, which is the terminal §6.3 requires always be
  available.
  """
  @spec noun(atom()) :: String.t()
  def noun(kind), do: Map.fetch!(@kind_nouns, kind)

  @doc """
  The noun a category is said by, with its article, or nil for a category these nouns do
  not name — where a composed name falls back to its kind's noun.
  """
  @spec category_noun(String.t() | nil) :: String.t() | nil
  def category_noun(category), do: Map.get(@category_nouns, category)

  defp compose(%Res{kind: kind} = res, category, agent_ids, target_id, named)
       when kind in [:address, :annotation] do
    # A region and a note are identified by what they are about, so the thing they
    # are about is the clause that carries them.
    about =
      case named[target_id] do
        nil -> nil
        nomen -> nomen.nomen_string
      end

    [preposition(kind), about]
    |> clause(head(res, category))
    |> with_agents(agent_ids, named)
    |> sentence()
  end

  defp compose(%Res{} = res, category, agent_ids, _target_id, named) do
    res
    |> head(category)
    |> with_agents(agent_ids, named)
    |> sentence()
  end

  # The head is the category's noun where the res has one, and its kind's
  # otherwise. §6.3's example opens "A photograph", which is the category.
  defp head(%Res{kind: kind}, category), do: category_noun(category) || noun(kind)

  defp preposition(:address), do: "of"
  defp preposition(:annotation), do: "on"

  defp clause([_preposition, nil], head), do: head
  defp clause([preposition, about], head), do: "#{head} #{preposition} #{about}"

  defp with_agents(head, [], _named), do: head

  defp with_agents(head, agent_ids, named) do
    names =
      agent_ids
      |> Enum.map(&named[&1])
      |> Enum.reject(&is_nil/1)
      |> Enum.map(& &1.nomen_string)
      |> Enum.uniq()

    # An agent that resolves to nothing itself is left out rather than described:
    # one composed name inside another says less than the clause it replaced.
    case names do
      [] -> head
      names -> "#{head}, with #{join(names)}"
    end
  end

  defp join([one]), do: one
  defp join([one, two]), do: "#{one} and #{two}"

  defp join(names) do
    {leading, [last]} = Enum.split(names, -1)

    "#{Enum.join(leading, ", ")} and #{last}"
  end

  # Only the first character rises. The rest is left as it stands, because most of
  # a composed name is proper nouns carrying their own case.
  defp sentence(<<first::utf8, rest::binary>>),
    do: String.upcase(<<first::utf8>>) <> rest <> "."

  # The work each res belongs to, or nil where it belongs to none, as `Catalog.work_of/1`
  # answers it: a region belongs to its target's, and a note to none.
  #
  # A region's target may be an address itself, which is then a track and addresses the
  # thing that carries it (`Pluteus.Catalog.Address`), so a second reading reaches the end.
  defp works_of(res_list, targets) do
    regions = for %Res{kind: :address, id: id} <- res_list, do: Map.fetch!(targets, id)
    tracks = address_targets(regions)

    reached =
      Map.new(res_list, fn
        %Res{kind: :address, id: id} ->
          target = Map.fetch!(targets, id)
          {id, Map.get(tracks, target, target)}

        %Res{id: id} ->
          {id, id}
      end)

    works = reached |> Map.values() |> Enum.uniq() |> Catalog.works_of_many()

    Map.new(reached, fn {id, carrier} -> {id, works[carrier]} end)
  end

  # A work's creators and the agents credited on it in force, which is what §6.3 reaches
  # for, so a name composed for a client says who the interface says. Both are gathered
  # for the whole page at once.
  defp agents_of(works) do
    work_ids = works |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.uniq()

    creators =
      Repo.all(
        from c in WorkCreator,
          where: c.work_id in ^work_ids,
          order_by: c.agent_id,
          select: {c.work_id, c.agent_id}
      )

    credits =
      Repo.all(
        from c in Credit.in_force(),
          where: c.work_id in ^work_ids and not is_nil(c.agent_id),
          order_by: [c.role, c.position],
          select: {c.work_id, c.agent_id}
      )

    by_work = Enum.group_by(creators ++ credits, &elem(&1, 0), &elem(&1, 1))

    Map.new(works, fn {res_id, work_id} ->
      {res_id, by_work |> Map.get(work_id, []) |> Enum.uniq()}
    end)
  end

  # What each region is of and each note is on.
  defp targets_of(res_list) do
    regions = for %Res{kind: :address, id: id} <- res_list, do: id
    notes = for %Res{kind: :annotation, id: id} <- res_list, do: id

    Map.merge(address_targets(regions), annotation_targets(notes))
  end

  defp address_targets([]), do: %{}

  defp address_targets(ids),
    do: Map.new(Repo.all(from a in Address, where: a.id in ^ids, select: {a.id, a.target_id}))

  defp annotation_targets([]), do: %{}

  defp annotation_targets(ids),
    do: Map.new(Repo.all(from a in Annotation, where: a.id in ^ids, select: {a.id, a.target_id}))
end
