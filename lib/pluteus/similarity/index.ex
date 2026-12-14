defmodule Pluteus.Similarity.Index do
  @moduledoc """
  The index of how the household's songs sound, worked out from what one tool measured at
  one version (spec-09 §10.2).

  Each measure is put on the library's own scale, its distance from the library's mean in
  standard deviations, and weighted by the registry. A song is then the direction that
  takes it from the library's middle, so two songs are near where they depart from the
  rest of the library in the same ways.

  A song lacking one of the measures is not in the index, and no value stands in for the
  one it lacks (§11.1).
  """

  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi
  alias Pluteus.Analysis
  alias Pluteus.Annotations
  alias Pluteus.Annotations.Derivation
  alias Pluteus.Annotations.ToolVersion
  alias Pluteus.Music.Shelf
  alias Pluteus.Repo
  alias Pluteus.Similarity.Registry
  alias Pluteus.Similarity.Vector

  @measurements "measurements"

  # Each row is three parameters of the 65,535 one statement takes.
  @rows_a_statement 5_000

  # A spread this small beside the mean is the rounding of a measure every song has alike.
  @rounding 1.0e-9

  @primary_key false
  @foreign_key_type UUIDv7
  schema "sound_indexes" do
    belongs_to :tool_version, ToolVersion, primary_key: true, type: UUIDv7

    field :layout, {:array, :map}
    field :spread, {:array, :float}
    field :songs, :integer
    field :measured, :integer
    field :latest_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  # --- Answering ----------------------------------------------------------------

  @doc """
  The index that answers: of those over the preferred tool's versions, the one holding the
  most songs and, of two holding as many, the newer version's. Nil where none is built.
  """
  @spec answering() :: t() | nil
  def answering do
    Repo.one(
      from i in __MODULE__,
        join: v in assoc(i, :tool_version),
        where: v.tool == ^tool(),
        order_by: [desc: i.songs, desc: v.sequence],
        limit: 1,
        preload: [tool_version: v]
    )
  end

  # --- Building -----------------------------------------------------------------

  @doc """
  Brings the index of the preferred tool's newest version up to what has been measured.

  An earlier version's index is left as it is while it is the one that answers, and goes
  at the pass after it stops being.
  """
  @spec refresh() :: :unchanged | :unmeasured | :built
  def refresh do
    retire(answering())

    case newest() do
      nil -> :unmeasured
      version -> refresh(version)
    end
  end

  defp refresh(version) do
    track_ids = Shelf.album_ids() |> Shelf.tracks() |> Enum.map(& &1.id) |> Enum.uniq()
    measured = measured(track_ids, version)

    {count, latest_at} =
      Repo.one!(
        from [a, d] in exclude(measured, :order_by), select: {count(a.id), max(d.derived_at)}
      )

    drawn = [
      layout: Registry.stored_layout(version.tool),
      measured: count,
      latest_at: latest_at
    ]

    cond do
      count == 0 ->
        :unmeasured

      built_from?(version, drawn) ->
        :unchanged

      true ->
        bodies = Repo.all(from a in measured, select: {a.target_id, a.body})
        build(version, drawn, bodies)
    end
  end

  defp built_from?(version, drawn) do
    Repo.exists?(from i in __MODULE__, where: i.tool_version_id == ^version.id, where: ^drawn)
  end

  defp newest do
    Repo.one(
      from v in ToolVersion, where: v.tool == ^tool(), order_by: [desc: v.sequence], limit: 1
    )
  end

  # The measurements in force of the songs given that the tool took at this version.
  defp measured(track_ids, version) do
    from a in Annotations.current(track_ids, @measurements),
      join: d in Derivation,
      on: d.id == a.derivation_id,
      where: d.tool_version_id == ^version.id
  end

  defp build(version, drawn, bodies) do
    vectors = vectors(bodies, Registry.layout(version.tool))

    index =
      struct!(
        %__MODULE__{
          tool_version_id: version.id,
          songs: length(vectors),
          spread: spread(vectors)
        },
        drawn
      )

    {:ok, _changes} =
      Multi.new()
      |> Multi.insert(:index, index,
        on_conflict: {:replace_all_except, [:tool_version_id, :inserted_at]},
        conflict_target: :tool_version_id
      )
      |> Multi.delete_all(:before, from(v in Vector, where: v.tool_version_id == ^version.id))
      |> Multi.run(:vectors, fn repo, _changes -> {:ok, insert(repo, version, vectors)} end)
      |> Repo.transaction(timeout: :infinity)

    :built
  end

  defp insert(repo, version, vectors) do
    for rows <- Enum.chunk_every(vectors, @rows_a_statement) do
      rows =
        for {track_id, vector} <- rows do
          %{tool_version_id: version.id, track_id: track_id, vector: Pgvector.new(vector)}
        end

      repo.insert_all(Vector, rows)
    end
  end

  defp retire(nil), do: :ok

  defp retire(%__MODULE__{tool_version: standing}) do
    Repo.delete_all(
      from i in __MODULE__,
        join: v in assoc(i, :tool_version),
        where: v.tool == ^standing.tool and v.sequence < ^standing.sequence
    )

    :ok
  end

  defp tool, do: @measurements |> Analysis.preferred() |> hd()

  # --- The arithmetic -----------------------------------------------------------

  @doc """
  The direction each song departs from the rest in, for the songs whose measurements hold
  every measure of the layout.

  A song at the middle of the library in every measure departs in no direction, and is
  left out.
  """
  @spec vectors([{Ecto.UUID.t(), map()}], [Registry.group()]) :: [{Ecto.UUID.t(), [float()]}]
  def vectors(bodies, layout) do
    whole =
      for {id, body} <- bodies, values = measures(body, layout), nil not in values do
        {id, values}
      end

    scales = whole |> Enum.map(&elem(&1, 1)) |> scales()

    weights =
      for %{weight: weight, measures: names} <- layout,
          _name <- names,
          do: weight / :math.sqrt(length(names))

    for {id, values} <- whole,
        placed = Enum.zip_with([values, scales, weights], &place/1),
        length = :math.sqrt(Enum.sum_by(placed, &(&1 * &1))),
        length > 0.0 do
      {id, Enum.map(placed, &(&1 / length))}
    end
  end

  # Nil for a measure the body lacks, and for one with no logarithm: a song with nothing in
  # its spectrum has no brightness.
  defp measures(body, layout) do
    for %{scale: scale, measures: names} <- layout, name <- names do
      case {scale, body[name]} do
        {_scale, nil} -> nil
        {:linear, value} -> value
        {:logarithmic, value} when value > 0 -> :math.log(value)
        {:logarithmic, _none} -> nil
      end
    end
  end

  # A measure every song has alike tells none from another.
  defp place([value, {mean, deviation}, weight]) do
    if deviation > abs(mean) * @rounding,
      do: (value - mean) / deviation * weight,
      else: 0.0
  end

  defp scales(rows), do: for({mean, variance} <- moments(rows), do: {mean, :math.sqrt(variance)})

  defp spread(vectors) do
    vectors |> Enum.map(&elem(&1, 1)) |> moments() |> Enum.map(&elem(&1, 1))
  end

  @doc """
  The mean and variance of each column of the rows given.
  """
  @spec moments([[number()]]) :: [{float(), float()}]
  def moments([]), do: []

  def moments([first | _] = rows) do
    count = length(rows)
    zeros = Enum.map(first, fn _value -> 0.0 end)

    means =
      rows
      |> Enum.reduce(zeros, fn row, sums -> Enum.zip_with(row, sums, &+/2) end)
      |> Enum.map(&(&1 / count))

    rows
    |> Enum.reduce(zeros, fn row, sums ->
      Enum.zip_with([row, means, sums], fn [value, mean, sum] -> sum + (value - mean) ** 2 end)
    end)
    |> Enum.zip_with(means, fn sum, mean -> {mean, sum / count} end)
  end
end
