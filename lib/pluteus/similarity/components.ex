defmodule Pluteus.Similarity.Components do
  @moduledoc """
  The component set of some songs: what they have in common, as one centre or as several
  where they fall into groups that stand apart (spec-09 §7.3).

  An artist with a folk record and an electronic one has a component for each, and a folk
  song is near the first whatever the second sounds like.

  A component weighs each measure by how consistent its songs are in it beside the library
  as a whole. What its songs all share counts for more than what they differ in.

  Fitting reads nothing but the vectors and draws nothing at random, so the same songs are
  always fitted to the same components.
  """

  alias Pluteus.Similarity.Index
  alias Pluteus.Similarity.Registry

  @enforce_keys [:centre, :lens]
  defstruct [:centre, :lens]

  @typedoc """
  `lens` is the square root of each measure's weight and `centre` is already multiplied by
  it, so a song's nearness is the cosine between `centre` and its vector times `lens`.
  """
  @type t :: %__MODULE__{centre: [float()], lens: [float()]}

  # A grouping that has not settled by now is trading single songs between two groups.
  @most_rounds 25

  # A group of one has no spread to weigh its measures by.
  @fewest_songs 2

  @doc """
  One song, every measure counting alike.
  """
  @spec of_song([float()]) :: t()
  def of_song(vector),
    do: %__MODULE__{centre: vector, lens: Enum.map(vector, fn _value -> 1.0 end)}

  @doc """
  The components of the songs whose vectors are given. `spread` is the variance of each
  measure across the library.

  Songs that cancel out, as two opposite ones do, have no middle to be near, and answer
  with no component.
  """
  @spec fit([[float()]], [float()]) :: [t()]
  def fit([], _spread), do: []

  def fit(vectors, spread) do
    vectors
    |> grouped()
    |> Enum.map(&component(&1, spread))
    |> Enum.filter(fn %{centre: centre} -> Enum.any?(centre, &(&1 != 0.0)) end)
  end

  # The grouping whose groups stand furthest apart, where they stand far enough apart to be
  # groups at all.
  defp grouped(vectors) do
    2..Registry.most_components()//1
    |> Enum.filter(&(length(vectors) >= @fewest_songs * &1))
    |> Enum.map(&split(vectors, &1))
    |> Enum.filter(&groups?/1)
    |> Enum.map(&{separation(&1), &1})
    |> Enum.filter(fn {separation, _groups} -> separation >= Registry.separation() end)
    |> Enum.max_by(&elem(&1, 0), fn -> {nil, [vectors]} end)
    |> elem(1)
  end

  defp groups?([_one]), do: false
  defp groups?(groups), do: Enum.all?(groups, &(length(&1) >= @fewest_songs))

  # k-means, begun from the song nearest the middle and then, one at a time, the song
  # furthest from every one chosen.
  defp split(vectors, count) do
    middle = centre(vectors)
    first = Enum.min_by(vectors, &apart(&1, middle))

    chosen =
      Enum.reduce(2..count, [first], fn _nth, chosen ->
        [Enum.max_by(vectors, &to_nearest(&1, chosen)) | chosen]
      end)

    settle(vectors, chosen, @most_rounds)
  end

  defp settle(vectors, centres, rounds) do
    groups =
      vectors
      |> Enum.group_by(fn vector -> Enum.min_by(centres, &apart(vector, &1)) end)
      |> Map.values()
      |> Enum.sort()

    case Enum.map(groups, &centre/1) do
      ^centres -> groups
      _moved when rounds == 1 -> groups
      moved -> settle(vectors, moved, rounds - 1)
    end
  end

  # How much nearer each song is to its own group's centre than to the next nearest's, as a
  # proportion, over all the songs.
  defp separation(groups) do
    centres = Enum.map(groups, &centre/1)

    margins =
      for {group, own} <- Enum.zip(groups, centres), vector <- group do
        within = :math.sqrt(apart(vector, own))
        beyond = :math.sqrt(to_nearest(vector, List.delete(centres, own)))
        (beyond - within) / max(beyond, within)
      end

    Enum.sum(margins) / length(margins)
  end

  defp component(group, spread) do
    steadying = Registry.steadying()
    songs = length(group)
    moments = Index.moments(group)

    lens =
      Enum.zip_with(moments, spread, fn {_mean, variance}, library ->
        steadied = (variance * songs + library * steadying) / (songs + steadying)
        if steadied == 0.0, do: 0.0, else: :math.sqrt(library / steadied)
      end)

    %__MODULE__{
      lens: lens,
      centre: Enum.zip_with(moments, lens, fn {mean, _variance}, weight -> mean * weight end)
    }
  end

  defp centre(vectors), do: vectors |> Index.moments() |> Enum.map(&elem(&1, 0))

  defp to_nearest(vector, centres), do: centres |> Enum.map(&apart(vector, &1)) |> Enum.min()

  # The square of the distance, which orders as the distance does.
  defp apart(one, other) do
    one |> Enum.zip_with(other, &((&1 - &2) ** 2)) |> Enum.sum()
  end
end
