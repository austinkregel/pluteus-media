defmodule Pluteus.Ingest.UntitledReading do
  @moduledoc "The reading a sound file that names no book is part of, from where it lies and how it is named."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.NarrationKey
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Streams
  alias Pluteus.Lifecycle
  alias Pluteus.Repo

  @enforce_keys [:kind, :root, :at, :key]
  defstruct [:kind, :root, :at, :key, :name, :sequence]

  @typedoc "A folder that is one reading, or a file that is one by itself, and the part the file asked about is of it."
  @type t :: %__MODULE__{
          kind: :folder | :file,
          root: String.t() | nil,
          at: String.t(),
          key: String.t(),
          name: String.t() | nil,
          sequence: non_neg_integer()
        }

  @doc "The reading a file is part of by where it lies, or nil for one in no folder."
  @spec of(Acquisition.t()) :: t() | nil
  def of(%Acquisition{inbox_directory: "."}), do: nil

  def of(%Acquisition{root: root, inbox_directory: directory} = acquisition) do
    beside = beside(acquisition)

    folder = %__MODULE__{
      kind: :folder,
      root: root,
      at: directory,
      key: key(:folder, [root, directory]),
      name: directory |> Path.basename() |> String.normalize(:nfc),
      sequence: Map.fetch!(sequences(beside), acquisition.id)
    }

    if numbered_from_the_first?(beside) or lying_at(folder) != [] do
      folder
    else
      %__MODULE__{
        kind: :file,
        root: root,
        at: acquisition.inbox_path,
        key: key(:file, [root, acquisition.inbox_path]),
        sequence: 1
      }
    end
  end

  defp numbered_from_the_first?(beside), do: Enum.any?(beside, &(&1.number in [0, 1]))

  defp key(kind, place), do: "#{kind}:" <> Jason.encode!(place)

  @doc "The key of a reading that no longer lies where its key said."
  @spec key_once_moved(t(), Ecto.UUID.t()) :: String.t()
  def key_once_moved(%__MODULE__{kind: kind}, digital_item_id), do: "#{kind}:#{digital_item_id}"

  @doc "Whether the files of a placed reading lie where this one does."
  @spec lies_at?(t(), Ecto.UUID.t()) :: boolean()
  def lies_at?(%__MODULE__{} = reading, digital_item_id) do
    parts =
      Repo.all(
        from a in Acquisition,
          where: a.digital_item_id == ^digital_item_id and a.state == :placed,
          select: struct(a, [:id, :root, :inbox_path, :inbox_released_at, :missing_since])
      )

    held = Enum.filter(parts, &held?/1)
    Enum.any?(if(held == [], do: parts, else: held), &at?(reading, &1))
  end

  defp held?(%Acquisition{root: nil}), do: true

  defp held?(%Acquisition{inbox_released_at: released, missing_since: missing}),
    do: released == nil and missing == nil

  defp at?(%{kind: :folder, root: root, at: at}, part),
    do: part.root == root and Path.dirname(part.inbox_path) == at

  defp at?(%{kind: :file, root: root, at: at}, part),
    do: part.root == root and part.inbox_path == at

  @doc "The live readings of this kind whose files lie where this one does now, whatever their key."
  @spec lying_at(t()) :: [%{manifestation_id: Ecto.UUID.t(), digital_item_id: Ecto.UUID.t()}]
  def lying_at(%__MODULE__{kind: kind} = reading) do
    lying = placed_at(kind, reading)
    live = Lifecycle.live_among(Enum.map(lying, & &1.digital_item_id))

    Enum.filter(
      lying,
      &(MapSet.member?(live, &1.digital_item_id) and lies_at?(reading, &1.digital_item_id))
    )
  end

  defp placed_at(kind, reading) do
    Repo.all(
      from k in NarrationKey,
        join: a in Acquisition,
        on: a.digital_item_id == k.narration_digital_item_id and a.state == :placed,
        where: fragment("starts_with(?, ?)", k.key, ^"#{kind}:"),
        where: fragment("? IS NOT DISTINCT FROM ?", a.root, ^reading.root),
        where: a.inbox_directory == ^directory(reading),
        distinct: true,
        order_by: k.narration_digital_item_id,
        select: %{
          manifestation_id: k.narration_manifestation_id,
          digital_item_id: k.narration_digital_item_id
        }
    )
  end

  defp directory(%{kind: :folder, at: at}), do: at
  defp directory(%{kind: :file, at: at}), do: Path.dirname(at)

  defp beside(%Acquisition{root: root, inbox_directory: directory}) do
    from(a in Acquisition,
      where: fragment("? IS NOT DISTINCT FROM ?", a.root, ^root),
      where: a.inbox_directory == ^directory and a.media_class == :audio,
      where: is_nil(a.category) or a.category == "audiobook",
      where: a.state in [:recorded, :stored, :identified, :placed],
      where: is_nil(a.root) or (is_nil(a.inbox_released_at) and is_nil(a.missing_since)),
      select: struct(a, [:id, :inbox_path, :probe, :container_tags])
    )
    |> Repo.all()
    |> Enum.map(&{&1, Place.embedded_tags(&1)})
    |> Enum.reject(fn {_file, tags} -> Streams.first(tags, Registry.audiobook().titled_by) end)
    |> Enum.map(fn {file, tags} ->
      %{id: file.id, name: in_name_order(file.inbox_path), number: number(file, tags)}
    end)
    |> Enum.sort_by(&{&1.name, &1.id})
  end

  defp number(file, tags) do
    Streams.number(tags, Registry.audiobook().sequenced_by) ||
      Registry.part_number(Place.base_name(file.inbox_path))
  end

  defp in_name_order(path) do
    ~r/\d+/
    |> Regex.split(path |> Place.base_name() |> String.downcase(), include_captures: true)
    |> Enum.map(fn run ->
      case Integer.parse(run) do
        {number, ""} -> number
        _words -> run
      end
    end)
  end

  defp sequences(beside) do
    {numbered, numberless} = Enum.split_with(beside, & &1.number)
    numbers = Enum.map(numbered, & &1.number)

    if numbers == Enum.uniq(numbers) do
      numberless
      |> Enum.with_index(Enum.max(numbers, fn -> 0 end) + 1)
      |> Map.new(fn {file, number} -> {file.id, number} end)
      |> Map.merge(Map.new(numbered, &{&1.id, &1.number}))
    else
      beside |> Enum.with_index(1) |> Map.new(fn {file, number} -> {file.id, number} end)
    end
  end
end
