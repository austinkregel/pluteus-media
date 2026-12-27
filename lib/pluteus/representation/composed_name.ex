defmodule Pluteus.Representation.ComposedName do
  @moduledoc "What a surface shows for a res that resolution returns no displayable name for."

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

  @category_nouns %{
    "album" => "Release",
    "music_recording" => "Recording",
    "audiobook" => "Audiobook",
    "podcast_episode" => "Podcast episode",
    "film" => "Film",
    "television_episode" => "Episode",
    "home_video" => "Home video",
    "music_video" => "Music video",
    "extra" => "Extra",
    "photograph" => "Photograph",
    "scan" => "Scan",
    "document" => "Document",
    "ebook" => "Ebook",
    "comic_issue" => "Comic issue",
    "video_game" => "Game",
    "cover_art" => "Cover",
    "lyrics" => "Lyric file",
    "subtitles" => "Subtitle track",
    "cue_sheet" => "Cue sheet",
    "playlist" => "Playlist",
    "log" => "Log",
    "description" => "Description",
    "metadata" => "Metadata file"
  }

  @kind_nouns %{
    res: "Thing",
    work: "Holding",
    expression: "Version",
    manifestation: "Edition",
    item: "Copy",
    digital_item: "File",
    asset: "Stored copy",
    person: "Person",
    collective_agent: "Group",
    artist: "Artist",
    nomen: "Name",
    place: "Place",
    time_span: "Period",
    address: "Region",
    annotation: "Note"
  }

  @doc "A composed name for each of the given res, keyed by identifier."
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

  @doc "A composed name for one res."
  @spec for_one(Res.t(), Profile.t()) :: String.t()
  def for_one(%Res{} = res, %Profile{} = profile),
    do: Map.fetch!(for_many([res], profile), res.id)

  @doc "The noun a res's kind is said by."
  @spec noun(atom()) :: String.t()
  def noun(kind), do: Map.fetch!(@kind_nouns, kind)

  @doc "The noun a category is said by, or nil."
  @spec category_noun(String.t() | nil) :: String.t() | nil
  def category_noun(category), do: Map.get(@category_nouns, category)

  defp compose(%Res{kind: kind} = res, category, agent_ids, target_id, named)
       when kind in [:address, :annotation] do
    about =
      case named[target_id] do
        nil -> nil
        nomen -> nomen.nomen_string
      end

    [preposition(kind), about]
    |> clause(head(res, category))
    |> with_agents(agent_ids, named)
  end

  defp compose(%Res{} = res, category, agent_ids, _target_id, named) do
    res
    |> head(category)
    |> with_agents(agent_ids, named)
  end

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

    case names do
      [] -> head
      names -> "#{head} · #{join(names)}"
    end
  end

  defp join([one]), do: one
  defp join([one, two]), do: "#{one} and #{two}"

  defp join(names) do
    {leading, [last]} = Enum.split(names, -1)

    "#{Enum.join(leading, ", ")} and #{last}"
  end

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
