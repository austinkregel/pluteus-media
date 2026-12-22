defmodule PluteusWeb.TrackPairs do
  @moduledoc "The tracks a song's page offers as the same as one of its own."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Browse.Search
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Category
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Work
  alias Pluteus.Catalog.WorkTypes
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Music
  alias Pluteus.Music.SongPage
  alias Pluteus.Repo
  alias PluteusWeb.Words

  @offered 8

  @doc "The tracks the playing recording is held as, each said by where it is held."
  @spec own(map()) :: [%{id: Ecto.UUID.t(), said: String.t()}]
  def own(%{playing: %{places: places}}) do
    for place <- places, do: %{id: place.song.id, said: where(place.song, place.album)}
  end

  @doc "The tracks offered for what was typed, other than the song's own tracks."
  @spec offers(Ecto.UUID.t() | nil, [Ecto.UUID.t()], String.t(), Profile.t()) ::
          {[map()], non_neg_integer()}
  def offers(this, own_ids, typed, %Profile{} = profile) do
    case String.trim(typed) do
      "" ->
        {[], 0}

      typed ->
        tracks =
          typed
          |> songs(profile)
          |> Enum.flat_map(&tracks(&1, profile))
          |> Enum.reject(&(&1.id in own_ids))

        offered =
          for track <- Enum.take(tracks, @offered),
              do: Map.put(track, :refused, refused(this, track.id))

        {offered, length(tracks)}
    end
  end

  @doc "What the finder says it found."
  @spec found_said(String.t(), [map()], non_neg_integer()) :: String.t()
  def found_said("", _offers, _total), do: ""
  def found_said(found, [], 0), do: "No other track matches “#{Words.isolated(found)}”"
  def found_said(_found, [_one], 1), do: "One track"

  def found_said(_found, offers, total) when length(offers) == total,
    do: "#{Words.capitalized(Words.number(total))} tracks"

  def found_said(_found, offers, total),
    do: "#{Words.capitalized(Words.number(length(offers)))} of #{Words.number(total)} tracks"

  defp songs(typed, profile) do
    categories =
      for category <- WorkTypes.categories(),
          WorkTypes.of_category(category) == "musical",
          category != Registry.release_category(),
          do: category

    reached =
      Repo.all(
        from w in Work,
          join: c in Category,
          on: c.res_id == w.id,
          where: w.id in subquery(Search.works(typed, profile)),
          where: c.scheme == ^Place.category_scheme() and c.value in ^categories,
          distinct: true,
          select: w.id
      )

    {ordered, _basis} = Search.ordered(reached, profile)

    Enum.filter(ordered, &SongPage.drawn?/1)
  end

  defp tracks(work_id, profile) do
    expressions = Repo.all(from e in Expression, where: e.work_id == ^work_id, order_by: e.id)

    for expression <- expressions,
        manifestation <- Catalog.manifestations_of(expression.id) do
      {song, album} =
        case Music.song(manifestation.id, profile) do
          {song, album} -> {song, album}
          nil -> {Music.recording(manifestation.id, profile), nil}
        end

      %{id: song.id, name: song.title, said: said(song, album)}
    end
  end

  defp said(song, album) do
    case song.artists do
      [] ->
        where(song, album)

      artists ->
        Enum.map_join(artists, ", ", &Words.isolated(&1.name)) <> " · " <> where(song, album)
    end
  end

  defp where(_song, nil), do: "A file on its own"
  defp where(%{track: nil}, album), do: "On #{Words.isolated(album.name)}"
  defp where(song, album), do: "On #{Words.isolated(album.name)}, track #{song.track}"

  defp refused(nil, _other), do: nil

  defp refused(this, other) do
    [left, right] = Enum.sort([this, other])

    case Repo.one(
           from c in Candidate,
             where: c.left_id == ^left and c.right_id == ^right,
             select: c.decision
         ) do
      nil -> nil
      :distinct -> "Already decided not the same"
      _level -> "Already decided as one"
    end
  end
end
