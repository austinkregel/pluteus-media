defmodule Pluteus.Trakt.Holdings do
  @moduledoc "The holdings a Trakt export's subjects name, by IMDb identifier and episode number."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry, as: Formats
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Serials
  alias Pluteus.Trakt.Export

  @scheme "imdb_title"

  @type t :: %{
          series: %{String.t() => [Ecto.UUID.t()]},
          numbered: %{{String.t(), pos_integer(), non_neg_integer()} => [Ecto.UUID.t()]},
          titles: %{String.t() => [Ecto.UUID.t()]}
        }

  @type unmatched ::
          :series_not_held
          | :episode_not_held
          | :film_not_held
          | :special
          | :season
          | :several_held

  @doc "The live holdings any of the subjects could name."
  @spec of([Export.subject()]) :: t()
  def of(subjects) do
    series =
      subjects
      |> Enum.map(& &1.series)
      |> named()
      |> Enum.filter(fn {_imdb, work} -> Serials.serial?(work) end)

    titles = subjects |> Enum.map(& &1.imdb) |> named() |> embodied()

    %{
      series: grouped(series),
      numbered: series |> Enum.flat_map(&numbered/1) |> live() |> grouped(),
      titles: titles |> live() |> grouped()
    }
  end

  @doc "The res a play, a pause or a rating of a subject belongs to."
  @spec find(t(), Export.subject()) :: {:ok, Ecto.UUID.t()} | {:unmatched, unmatched()}
  def find(_holdings, %{type: :season}), do: {:unmatched, :season}
  def find(_holdings, %{type: :episode, season: 0}), do: {:unmatched, :special}

  def find(holdings, %{type: :series} = subject),
    do: only(holdings.series[subject.series], :series_not_held)

  def find(holdings, %{type: :film} = subject),
    do: only(holdings.titles[subject.imdb], :film_not_held)

  def find(holdings, %{type: :episode} = subject) do
    if Map.has_key?(holdings.series, subject.series) do
      only(
        holdings.numbered[{subject.series, subject.season, subject.number}],
        :episode_not_held
      )
    else
      only(holdings.titles[subject.imdb], :series_not_held)
    end
  end

  defp only(nil, reason), do: {:unmatched, reason}
  defp only([res_id], _reason), do: {:ok, res_id}
  defp only([_one, _another | _more], _reason), do: {:unmatched, :several_held}

  defp named(identifiers) do
    identifiers = identifiers |> Enum.reject(&is_nil/1) |> Enum.uniq()

    pairs =
      Repo.all(
        from n in Nomen,
          where: n.scheme == @scheme and n.nomen_string in ^identifiers,
          distinct: true,
          select: {n.nomen_string, n.res_id}
      )

    live(pairs)
  end

  defp embodied(pairs) do
    works = Enum.map(pairs, &elem(&1, 1))

    manifestations =
      Repo.all(
        from b in Embodiment,
          join: x in Expression,
          on: x.id == b.expression_id,
          where: x.work_id in ^works and not b.augmentation,
          distinct: true,
          select: {x.work_id, b.manifestation_id}
      )
      |> grouped()

    for {imdb, work} <- pairs, res_id <- Map.get(manifestations, work, []), do: {imdb, res_id}
  end

  defp numbered({imdb, work}) do
    stride = Formats.season_stride(Catalog.category_of(work, Place.category_scheme()))

    case Serials.gathering(work) do
      nil ->
        []

      manifestation ->
        for part <- Catalog.parts_of(manifestation),
            {season, number} = Serials.seasoned(part.position, stride),
            season != nil,
            do: {{imdb, season, number}, part.part_id}
    end
  end

  defp live(pairs) do
    live = pairs |> Enum.map(&elem(&1, 1)) |> Lifecycle.live_among()
    Enum.filter(pairs, fn {_key, res_id} -> MapSet.member?(live, res_id) end)
  end

  defp grouped(pairs), do: Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
end
