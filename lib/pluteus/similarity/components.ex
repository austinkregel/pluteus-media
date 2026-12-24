defmodule Pluteus.Similarity.Components do
  @moduledoc "The component set of some songs: one centre, or several where they fall into groups."

  alias Pluteus.Similarity.Index
  alias Pluteus.Similarity.Registry

  @enforce_keys [:centre, :lens]
  defstruct [:centre, :lens]

  @typedoc "A component: its centre, and the weight of each measure."
  @type t :: %__MODULE__{centre: [float()], lens: [float()]}

  @most_rounds 25

  @fewest_songs 2

  @doc "One song, every measure counting alike."
  @spec of_song([float()]) :: t()
  def of_song(vector),
    do: %__MODULE__{centre: vector, lens: Enum.map(vector, fn _value -> 1.0 end)}

  @doc "The components of the songs whose vectors are given, against the library's spread."
  @spec fit([[float()]], [float()]) :: [t()]
  def fit([], _spread), do: []

  def fit(vectors, spread) do
    vectors
    |> grouped()
    |> Enum.map(&component(&1, spread))
    |> Enum.filter(fn %{centre: centre} -> Enum.any?(centre, &(&1 != 0.0)) end)
  end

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

  defp apart(one, other) do
    one |> Enum.zip_with(other, &((&1 - &2) ** 2)) |> Enum.sum()
  end
end
