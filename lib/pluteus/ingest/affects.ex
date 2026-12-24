defmodule Pluteus.Ingest.Affects do
  @moduledoc "What each of many findings is about, said as the things a person would recognise."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Storage

  @type affected ::
          {:holding, Ecto.UUID.t()}
          | {:arrived, String.t()}
          | {:in_library, String.t(), String.t()}
          | {:bytes, String.t()}
          | {:corpus, String.t()}
          | {:artist, Ecto.UUID.t()}
          | {:gone, Ecto.UUID.t()}

  @doc "What each finding is about, keyed by the finding's identifier."
  @spec of([Finding.t()]) :: %{Ecto.UUID.t() => [affected()]}
  def of(findings) do
    acquisitions = acquisitions(findings)
    carried = carried(findings)

    held =
      findings
      |> Enum.flat_map(&reached(&1, acquisitions, carried))
      |> Enum.uniq()

    works = Catalog.works_of_many(held)
    live = Lifecycle.live_among(Map.values(works))

    Map.new(findings, fn finding ->
      {finding.id, finding |> affected(acquisitions, carried, works, live) |> Enum.uniq()}
    end)
  end

  @doc "What each digital item belongs to, keyed by the item."
  @spec items([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => affected()}
  def items(item_ids) do
    works = Catalog.works_of_many(item_ids)
    live = Lifecycle.live_among(Map.values(works))

    Map.new(item_ids, &{&1, held(&1, works, live)})
  end

  defp affected(finding, acquisitions, carried, works, live) do
    held = for res <- reached(finding, acquisitions, carried), do: held(res, works, live)

    arrived(finding, acquisitions, held) ++
      held ++
      bytes(finding) ++ corpus(finding) ++ artist(finding)
  end

  defp held(res, works, live) do
    case Map.fetch(works, res) do
      {:ok, work} -> if MapSet.member?(live, work), do: {:holding, work}, else: {:gone, res}
      :error -> {:gone, res}
    end
  end

  defp reached(finding, acquisitions, carried) do
    placed =
      case acquisitions[finding.acquisition_id] do
        %{digital_item_id: nil} -> []
        %{digital_item_id: item} -> [item]
        nil -> []
      end

    named = if finding.digital_item_id, do: [finding.digital_item_id], else: []

    input =
      if finding.input_id, do: [Map.get(carried, finding.input_id, finding.input_id)], else: []

    placed ++ named ++ input ++ named_in(finding.detail)
  end

  defp named_in(detail) do
    List.wrap(detail["releases"]) ++ List.wrap(detail["serial_manifestation_id"])
  end

  defp arrived(finding, acquisitions, held) do
    case acquisitions[finding.acquisition_id] do
      nil ->
        []

      %{root: root, inbox_path: path} when is_binary(root) ->
        [{:in_library, root, path}]

      %{inbox_path: path} ->
        if Enum.any?(held, &match?({:holding, _}, &1)), do: [], else: [{:arrived, path}]
    end
  end

  defp bytes(%Finding{location: nil}), do: []

  defp bytes(%Finding{acquisition_id: nil, location: location}) do
    if Storage.library?(location) do
      {root, path} = Storage.library_name_and_path!(location)
      [{:in_library, root, path}]
    else
      [{:bytes, location}]
    end
  end

  defp bytes(%Finding{}), do: []

  defp corpus(%Finding{corpus: nil}), do: []
  defp corpus(%Finding{corpus: corpus}), do: [{:corpus, corpus}]

  defp artist(%Finding{musicbrainz_id: nil}), do: []
  defp artist(%Finding{musicbrainz_id: id}), do: [{:artist, id}]

  defp acquisitions(findings) do
    ids = findings |> Enum.map(& &1.acquisition_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    Map.new(
      Repo.all(
        from a in Acquisition,
          where: a.id in ^ids,
          select:
            {a.id, %{digital_item_id: a.digital_item_id, root: a.root, inbox_path: a.inbox_path}}
      )
    )
  end

  defp carried(findings) do
    ids = findings |> Enum.map(& &1.input_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    streams =
      Repo.all(from a in Address, where: a.id in ^ids, select: {a.id, a.target_id})

    parts =
      Repo.all(from a in Asset, where: a.id in ^ids, select: {a.id, a.digital_item_id})

    Map.new(streams ++ parts)
  end
end
