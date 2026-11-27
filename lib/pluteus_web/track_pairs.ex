defmodule PluteusWeb.TrackPairs do
  @moduledoc """
  The tracks a song's page offers as the same as one of its own, for a person to raise the
  pair and decide it on the findings surface (spec-03 §8.3, [spec-10] §15.4).

  A pair of holdings is two tracks, since a track is the holding every level of sameness is
  reached from: the song it is of, the recording, the edition and the file. So the page
  pairs a track of the recording that plays with a track found by what a person types.

  What is typed reaches songs the way a search does (`Pluteus.Browse.Search.works/2`): by a
  song's own names and by the names of whoever is credited on it, which is how a person
  remembers a song. Each song reached offers every track it is held as, said by who
  performs it and where it is held, since two tracks of one name are told apart by that.
  """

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

  # As many as a finder offers before a person narrows what they typed.
  @offered 8

  @doc """
  The tracks the recording that plays is held as, each said by where it is held: the side
  of the pair this page is. A recording held on two releases is one recording held twice,
  and which of the two a pair is about decides what deciding it at the level of an edition
  or a file joins, so the page asks rather than choosing.
  """
  @spec own(map()) :: [%{id: Ecto.UUID.t(), said: String.t()}]
  def own(%{playing: %{places: places}}) do
    for place <- places, do: %{id: place.song.id, said: where(place.song, place.album)}
  end

  @doc """
  The tracks offered for what was typed, other than this song's own `own` tracks: at most
  as many as a finder offers, each with the reason it cannot be raised against `this`
  where a decision about the two already stands. Nothing typed offers nothing.

  Answers the offers and how many tracks were found in all, so the finder can say where it
  offers only the first of them.
  """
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

  @doc """
  What the finder says it found, which is also what the page announces.
  """
  @spec found_said(String.t(), [map()], non_neg_integer()) :: String.t()
  def found_said("", _offers, _total), do: ""
  def found_said(_found, [], 0), do: "No other track is found for that."
  def found_said(_found, [_one], 1), do: "One track found for that."

  def found_said(_found, offers, total) when length(offers) == total,
    do: "#{Words.capitalized(Words.number(total))} tracks found for that."

  def found_said(_found, offers, total),
    do:
      "The first #{Words.number(length(offers))} of #{Words.number(total)} tracks found " <>
        "for that. Type more to narrow them."

  # The songs a term reaches, in §6.4's order: works of the musical type that are not
  # releases, which is what `SongPage.drawn?/1` presents.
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

  # A pair already decided is not raised again, so it is offered as refused rather than
  # refused once chosen. Nothing is refused before this page's own track is chosen.
  defp refused(nil, _other), do: nil

  defp refused(this, other) do
    [left, right] = Enum.sort([this, other])

    case Repo.one(
           from c in Candidate,
             where: c.left_id == ^left and c.right_id == ^right,
             select: c.decision
         ) do
      nil -> nil
      :distinct -> "These two were decided not to be the same"
      _level -> "These two were decided to be one already"
    end
  end
end
