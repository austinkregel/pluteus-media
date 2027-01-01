defmodule Pluteus.Ingest.SaidCover do
  @moduledoc "The holdings a picture a person said is a cover describes."

  import Ecto.Query, only: [dynamic: 2, from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo

  @kind "cover_art"
  @never_described [:companion, :image]

  @typedoc "Why a picture describes nothing as a cover."
  @type refusal ::
          :covered
          | :holding_arriving
          | :holding_not_added
          | :no_holding
          | {:several_holdings, [Ecto.UUID.t()]}

  @doc "The companion kind a cover is."
  @spec kind() :: String.t()
  def kind, do: @kind

  @doc "Whether a person said this file is a cover."
  @spec said?(Acquisition.t()) :: boolean()
  def said?(%Acquisition{said_kind: said, companion_kind: kind}),
    do: said == @kind and kind == @kind

  @doc "The manifestations without a cover that a picture would be the cover of, or why there is none."
  @spec describes(Acquisition.t()) :: {:ok, [Ecto.UUID.t(), ...]} | {:error, refusal()}
  def describes(%Acquisition{} = picture) do
    with {:ok, held} <- held(picture) do
      case Enum.reject(held, &covered?/1) do
        [] -> {:error, :covered}
        uncovered -> {:ok, uncovered}
      end
    end
  end

  @doc "The placed covers a person said that a holding placed from this file may be described by."
  @spec awaiting(Acquisition.t()) :: [Acquisition.t()]
  def awaiting(%Acquisition{media_class: class}) when class in @never_described, do: []

  def awaiting(%Acquisition{} = placed) do
    linked =
      from l in Association,
        where: l.refinement == ^Place.companion_link(@kind),
        where: l.subject_id == parent_as(:item).manifestation_id

    named = named_from(placed.inbox_directory, Place.base_name(placed.inbox_path))

    Repo.all(
      from a in lying_with(placed),
        join: d in DigitalItem,
        as: :item,
        on: d.id == a.digital_item_id,
        where: a.state == :placed and a.said_kind == ^@kind and a.companion_kind == ^@kind,
        where: ^dynamic([a], ^named or not exists(linked)),
        order_by: a.id
    )
  end

  defp held(picture) do
    case named_for(picture) do
      [] -> held_by_directory(picture)
      named -> held_by_name(named)
    end
  end

  defp held_by_name(named) do
    live = for %{live: true, manifestation_id: id} <- named, do: id

    cond do
      live != [] -> {:ok, Enum.uniq(live)}
      Enum.any?(named, &arriving?/1) -> {:error, :holding_arriving}
      Enum.any?(named, &(&1.state != :placed)) -> {:error, :holding_not_added}
      true -> {:error, :no_holding}
    end
  end

  defp arriving?(%{state: state, found: found}), do: state != :placed and not found

  defp named_for(picture) do
    base = Place.base_name(picture.inbox_path)
    [shortest | _further] = String.split(base, ".")

    named =
      from(media_with(picture), where: ^named_from(picture.inbox_directory, shortest))
      |> Repo.all()
      |> Enum.group_by(&Place.base_name(&1.inbox_path))

    under =
      named
      |> Map.keys()
      |> Enum.filter(&String.starts_with?(base, &1 <> "."))
      |> Enum.max_by(&String.length/1, fn -> nil end)

    named[base] || Map.get(named, under, [])
  end

  defp held_by_directory(picture) do
    media = Repo.all(media_with(picture))

    if Enum.any?(media, &arriving?/1) do
      {:error, :holding_arriving}
    else
      media
      |> Enum.filter(& &1.live)
      |> Enum.map(& &1.manifestation_id)
      |> Enum.uniq()
      |> one_release()
    end
  end

  defp one_release(manifestations) do
    Enum.reduce_while(manifestations, {:error, :no_holding}, fn manifestation, found ->
      case {Place.release_of(manifestation), found} do
        {release, {:error, :no_holding}} -> {:cont, {:ok, [release]}}
        {release, {:ok, [release]}} -> {:cont, found}
        {another, {:ok, [release]}} -> {:halt, {:error, {:several_holdings, [release, another]}}}
      end
    end)
  end

  defp media_with(picture) do
    open =
      from f in Finding,
        where: f.acquisition_id == parent_as(:lying).id and is_nil(f.cleared_at)

    from a in lying_with(picture),
      as: :lying,
      left_join: d in DigitalItem,
      on: d.id == a.digital_item_id,
      where: a.id != ^picture.id,
      where: a.state in [:recorded, :stored, :identified, :placed],
      where: is_nil(a.media_class) or a.media_class not in ^@never_described,
      order_by: a.id,
      select: %{
        inbox_path: a.inbox_path,
        state: a.state,
        manifestation_id: d.manifestation_id,
        live:
          not is_nil(d.id) and
            d.id not in subquery(from r in RecycledRes, select: r.res_id) and
            d.id not in subquery(from t in Tombstone, select: t.res_id),
        found: exists(open)
      }
  end

  defp lying_with(%Acquisition{root: nil, inbox_directory: directory}),
    do: from(a in Acquisition, where: is_nil(a.root) and a.inbox_directory == ^directory)

  defp lying_with(%Acquisition{root: root, inbox_directory: directory}) do
    from a in Acquisition,
      where: a.root == ^root and a.inbox_directory == ^directory,
      where: is_nil(a.inbox_released_at)
  end

  defp named_from(directory, base) do
    beginning = if directory == ".", do: base, else: Path.join(directory, base)

    dynamic(
      [a],
      fragment(
        "starts_with(normalize(?, NFC), normalize(?, NFC))",
        a.inbox_path,
        type(^beginning, :string)
      )
    )
  end

  defp covered?(manifestation_id),
    do: Cover.for_manifestation(manifestation_id, Catalog.work_of(manifestation_id)) != nil
end
