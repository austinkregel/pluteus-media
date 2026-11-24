defmodule Pluteus.Music.SongPage do
  @moduledoc """
  What a song's page shows ([spec-10] §8.4, §8.1): the song, through the recording that
  plays for the person looking, the other recordings of it they may choose between, and
  what is known of the one that plays.

  A song is a work, and each of its recordings an expression of it. Which one plays is
  §8.1's selection (`Pluteus.Catalog.Selection`): the person's own choice, then the one
  nearest what the song is, then their preference, and where nothing tells two apart the
  first of them, said as nobody's choice so the page can ask.

  Each recording is described by where it is held: on a release, as a track of it, or as
  a file on its own. A recording held in several places — the same recording on an album
  and a compilation — is one recording held twice, and is said with every place.

  What kind of recording each is (spec-01 §6.5's performance) is a person's to say, and
  who said it is said with it ([spec-10] §15.3). Every recording another was decided to be
  the same song as is listed with who decided it, so the decision can be changed from
  here (§15.4).
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Representative
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Selection
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Music
  alias Pluteus.Music.Release
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias Pluteus.Reading
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName

  @typedoc "One place a recording is held: a track of a release, or a file on its own."
  @type place :: %{song: Music.Song.t(), album: Music.Album.t() | nil, year: String.t() | nil}

  @typedoc "One recording of the song, as the page offers it."
  @type version :: %{
          expression_id: Ecto.UUID.t(),
          places: [place()],
          length_ms: non_neg_integer() | nil,
          kind: String.t() | nil,
          said: %{by: String.t(), at: DateTime.t()} | nil
        }

  @doc """
  Whether a work is a song this page presents: a work of the musical type that is not a
  release. A release is musical too, and is presented by the surface it is played on
  ([spec-10] §12.1), where its tracks are; a song is one of those tracks' works, and is
  presented by the page about it.
  """
  @spec drawn?(Ecto.UUID.t()) :: boolean()
  def drawn?(work_id) do
    Representative.type_of(work_id) == "musical" and
      Catalog.category_of(work_id, Place.category_scheme()) != Registry.release_category()
  end

  @doc """
  What the page about one song shows, for one principal.
  """
  @spec of(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: map()
  def of(work_id, principal_id, %Profile{} = profile) do
    selection = Selection.for_principal(work_id, principal_id, profile)
    expressions = Repo.all(from e in Expression, where: e.work_id == ^work_id, order_by: e.id)
    joined = joined(work_id)
    names = said_by_names(expressions, joined, profile)
    versions = Enum.map(expressions, &version(&1, names, profile))
    playing = Enum.find(versions, &(&1.expression_id == selection.expression.id))

    %{
      work_id: work_id,
      category: Catalog.category_of(work_id, Place.category_scheme()),
      name: name(work_id, profile),
      selection: selection,
      versions: versions,
      playing: playing,
      artists: artists(playing),
      performed_as: performed_as(work_id, selection.expression.id),
      held_as: held_as(playing),
      also: also(joined, names, profile)
    }
  end

  defp name(work_id, profile) do
    case Resolution.resolve_many([work_id], profile) do
      %{^work_id => nomen} -> nomen.nomen_string
      %{} -> [Repo.get!(Res, work_id)] |> ComposedName.for_many(profile) |> Map.fetch!(work_id)
    end
  end

  defp version(%Expression{} = expression, names, profile) do
    places =
      for manifestation <- Catalog.manifestations_of(expression.id) do
        case Music.song(manifestation.id, profile) do
          {song, album} -> %{song: song, album: album, year: year(song.id, album.id)}
          nil -> %{song: Music.recording(manifestation.id, profile), album: nil, year: nil}
        end
      end

    kind = expression.significant_attributes["performance"]

    %{
      expression_id: expression.id,
      places: places,
      length_ms: places |> Enum.map(&Release.song_ms(&1.song)) |> Enum.find(&is_integer/1),
      kind: kind,
      said: kind && said(expression.attributes_said["performance"], names)
    }
  end

  # The year a release says it was issued in, from the track's own date where it states
  # one and the release's otherwise. A date is stated as written, year first.
  defp year(track_id, album_id) do
    case Reading.stated(track_id) || Reading.stated(album_id) do
      nil -> nil
      <<year::binary-size(4), _rest::binary>> -> year
      year -> year
    end
  end

  defp said(nil, _names), do: nil

  defp said(%{"by" => by, "at" => at}, names) do
    {:ok, at, 0} = DateTime.from_iso8601(at)
    %{by: Map.fetch!(names, by), at: at}
  end

  # The pairs decided to be one song whose surviving song is this one: by a member on the
  # findings surface or the native API, or by matching (spec-05 §8.4).
  defp joined(work_id) do
    Repo.all(
      from c in Candidate,
        where: c.decision == :same_work,
        where: fragment("?->>'kept' = ?", c.moved, ^work_id),
        order_by: [c.decided_at, c.id]
    )
  end

  # Everyone the page says said something, by the name each is known by. Matching speaks
  # as the System principal, and is said as matching rather than as a principal nobody is.
  defp said_by_names(expressions, joined, profile) do
    system = Principals.system!().id

    principals =
      (Enum.flat_map(expressions, fn e ->
         for {_attr, %{"by" => by}} <- e.attributes_said, do: by
       end) ++
         Enum.map(joined, & &1.decided_by))
      |> Enum.uniq()

    persons =
      Repo.all(from p in Principal, where: p.id in ^principals, select: {p.id, p.person_id})
      |> Map.new()

    resolved =
      persons |> Map.values() |> Enum.reject(&is_nil/1) |> Resolution.resolve_many(profile)

    Map.new(principals, fn
      ^system -> {system, "matching"}
      id -> {id, person_name(persons[id], resolved)}
    end)
  end

  defp person_name(nil, _resolved), do: "a principal with no person of its own"

  defp person_name(person, resolved),
    do: resolved |> Map.fetch!(person) |> Map.fetch!(:nomen_string)

  defp also(joined, names, profile) do
    expressions =
      for c <- joined, {expression, _work} <- c.moved["expressions"], do: {c, expression}

    ids = Enum.map(expressions, &elem(&1, 1))
    resolved = Resolution.resolve_many(ids, profile)
    unnamed = Repo.all(from r in Res, where: r.id in ^(ids -- Map.keys(resolved)))
    composed = ComposedName.for_many(unnamed, profile)

    for {candidate, expression} <- expressions do
      %{
        candidate: candidate,
        expression_id: expression,
        name:
          if(resolved[expression],
            do: resolved[expression].nomen_string,
            else: composed[expression]
          ),
        said_by: Map.fetch!(names, candidate.decided_by),
        said_at: candidate.decided_at
      }
    end
  end

  # Who performs the recording that plays, each linked at the page of the kind it is.
  defp artists(%{places: [%{song: song} | _rest]}) do
    kinds =
      Repo.all(
        from r in Res, where: r.id in ^Enum.map(song.artists, & &1.id), select: {r.id, r.kind}
      )
      |> Map.new()

    for artist <- song.artists,
        do: %{id: artist.id, name: artist.name, kind: Map.fetch!(kinds, artist.id)}
  end

  defp artists(%{places: []}), do: []

  # Where the credits naming its performers came from: the file's tags, or a member's
  # correction, which outranks them (spec-04 §6.4). The recording's own credits are read
  # where there are any, as `Pluteus.Music` reads them, and the song's otherwise.
  defp performed_as(work_id, expression_id) do
    provenances =
      Repo.all(
        from c in Credit.in_force(),
          where: c.role == :artist,
          where: c.expression_id == ^expression_id or c.work_id == ^work_id,
          select: {c.expression_id, c.provenance}
      )

    own = for {^expression_id, provenance} <- provenances, do: provenance
    chosen = if own != [], do: own, else: Enum.map(provenances, &elem(&1, 1))

    cond do
      chosen == [] -> nil
      :local in chosen -> :local
      :automatic in chosen -> :automatic
      true -> :seeded
    end
  end

  defp held_as(%{places: [%{song: song} | _rest]} = playing),
    do: %{format: Release.song_held_as(song), length_ms: playing.length_ms}

  defp held_as(%{places: []}), do: nil
end
