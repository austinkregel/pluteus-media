defmodule Pluteus.Similarity do
  @moduledoc "Songs that sound alike, from what was measured of the household's own recordings."

  import Ecto.Query

  alias Pluteus.Catalog.Profile
  alias Pluteus.Music.Billing
  alias Pluteus.Music.Shelf
  alias Pluteus.Repo
  alias Pluteus.Similarity.Components
  alias Pluteus.Similarity.Index
  alias Pluteus.Similarity.Registry
  alias Pluteus.Similarity.Vector

  @type near :: {Shelf.track(), float()}

  @at_a_time 200

  @no_arc 1.0e-6

  @doc "The songs nearest one song, nearest first."
  @spec nearest(Ecto.UUID.t(), non_neg_integer()) :: [near()]
  def nearest(track_id, count) do
    case Index.answering() do
      nil -> []
      index -> chosen(index, [track_id], [track_id], 1.0, count)
    end
  end

  @doc "Songs to play after some, nearest first, with no artist above its share."
  @spec radio([Ecto.UUID.t()], non_neg_integer()) :: [Shelf.track()]
  def radio(track_ids, count) do
    played = if match?([_one], track_ids), do: track_ids, else: []

    case Index.answering() do
      nil ->
        []

      index ->
        index
        |> chosen(track_ids, played, Registry.artist_share(), count)
        |> Enum.map(&elem(&1, 0))
    end
  end

  @doc "A way from one song to another through songs between them, in the order their similarity falls."
  @spec path(Ecto.UUID.t(), Ecto.UUID.t(), pos_integer()) :: [near()]
  def path(from_id, to_id, count) do
    with %Index{} = index <- Index.answering(),
         %{^from_id => from, ^to_id => to} <- vectors(index, [from_id, to_id]),
         between = between(index, from, to),
         %{^from_id => first, ^to_id => last} <- Map.new(between, &{&1.track.id, &1}) do
      Enum.map(way(first, last, between, count), &{&1.track, similarity(&1.to_first)})
    else
      _no_way -> []
    end
  end

  defp near_to(index, track_ids) do
    index
    |> vectors(track_ids)
    |> Map.values()
    |> components(index)
    |> ranked(index)
  end

  defp components([one], _index), do: [Components.of_song(one)]
  defp components(several, index), do: several |> Enum.sort() |> Components.fit(index.spread)

  defp ranked([], _index), do: []

  defp ranked(components, index) do
    nearest =
      components
      |> Enum.map(fn %{centre: centre, lens: lens} ->
        dynamic([v], fragment("1 - ((? * ?) <=> ?)", v.vector, ^vector(lens), ^vector(centre)))
      end)
      |> Enum.reduce(fn one, other -> dynamic([v], fragment("greatest(?, ?)", ^one, ^other)) end)

    Repo.all(
      from v in Vector,
        where: v.tool_version_id == ^index.tool_version_id,
        order_by: ^[desc: nearest, asc: dynamic([v], v.track_id)],
        select: ^%{id: dynamic([v], v.track_id), cosine: nearest}
    )
    |> Enum.map(&{&1.id, similarity(&1.cosine)})
  end

  defp vectors(index, track_ids) do
    Map.new(
      Repo.all(
        from v in Vector,
          where: v.tool_version_id == ^index.tool_version_id and v.track_id in ^track_ids,
          select: {v.track_id, v.vector}
      ),
      fn {id, vector} -> {id, Pgvector.to_list(vector)} end
    )
  end

  defp vector(list), do: Pgvector.new(list)

  defp similarity(cosine), do: (1 + cosine) / 2

  defp chosen(index, track_ids, played, share, count) do
    most = ceil(count * share)

    index
    |> near_to(track_ids)
    |> Stream.chunk_every(@at_a_time)
    |> Stream.flat_map(fn several ->
      similarities = Map.new(several)

      for song <- described(index, Enum.map(several, &elem(&1, 0))),
          do: {song, similarities[song.track.id]}
    end)
    |> Stream.transform({described(index, played), %{}}, fn {song, similarity}, {taken, given} ->
      if heard?(song, taken) or Enum.any?(song.artist_ids, &(given[&1] == most)) do
        {[], {taken, given}}
      else
        one_more = Map.new(song.artist_ids, &{&1, Map.get(given, &1, 0) + 1})
        {[{song.track, similarity}], {[song | taken], Map.merge(given, one_more)}}
      end
    end)
    |> Enum.take(count)
  end

  defp described(index, track_ids) do
    placed = track_ids |> Shelf.placed() |> Enum.uniq_by(& &1.id)
    %{works: works, songs: artists} = Billing.of([], placed, %Profile{})
    tracks = Map.new(placed, &{&1.id, &1})
    names = Shelf.names(Map.keys(tracks), %Profile{})
    vectors = vectors(index, Map.keys(tracks))

    for id <- track_ids, track = tracks[id], vector = vectors[id] do
      %{
        track: track,
        work_id: works[id],
        artist_ids: Enum.map(artists[id], & &1.id),
        name: names[id] && String.downcase(names[id]),
        vector: vector
      }
    end
  end

  defp heard?(song, taken) do
    Enum.any?(taken, fn other ->
      named = if song.name && song.name == other.name, do: :under_one_name, else: :under_any_name

      song.work_id == other.work_id or
        similarity(dot(song.vector, other.vector)) >= Registry.same_song(named)
    end)
  end

  defp dot(one, other), do: one |> Enum.zip_with(other, &(&1 * &2)) |> Enum.sum()

  defp between(index, from, to) do
    cosines =
      Repo.all(
        from v in Vector,
          where: v.tool_version_id == ^index.tool_version_id,
          where:
            fragment("? <=> ?", v.vector, ^vector(from)) <=
              fragment("?::vector <=> ?", ^vector(to), ^vector(from)),
          order_by: v.track_id,
          select:
            {v.track_id,
             {fragment("1 - (? <=> ?)", v.vector, ^vector(from)),
              fragment("1 - (? <=> ?)", v.vector, ^vector(to))}}
      )

    by_id = Map.new(cosines)

    for song <- described(index, Enum.map(cosines, &elem(&1, 0))) do
      {to_first, to_last} = by_id[song.track.id]
      Map.merge(song, %{to_first: to_first, to_last: to_last})
    end
  end

  defp way(%{track: %{id: id}} = first, %{track: %{id: id}}, _between, _count), do: [first]

  defp way(first, last, between, count) do
    angle = :math.acos(last.to_first)

    {_left, [^last, ^first | middle]} =
      Enum.reduce(1..(count - 2)//1, {between, [last, first]}, fn step, {left, taken} ->
        {of_first, of_last} = on_the_arc(angle, step / (count - 1))
        take(left, taken, &(of_first * &1.to_first + of_last * &1.to_last))
      end)

    [first | Enum.sort_by(middle, &{-&1.to_first, &1.track.id})] ++ [last]
  end

  defp on_the_arc(angle, along) do
    if :math.sin(angle) > @no_arc,
      do: {:math.sin((1 - along) * angle), :math.sin(along * angle)},
      else: {1 - along, along}
  end

  defp take([], [last, first | middle], _nearness), do: {[], [last, first | middle]}

  defp take(left, [last, first | middle] = taken, nearness) do
    found = Enum.max_by(left, nearness)
    left = List.delete(left, found)

    if heard?(found, taken),
      do: take(left, taken, nearness),
      else: {left, [last, first, found | middle]}
  end
end
