defmodule Pluteus.Ingest.Affects do
  @moduledoc """
  What each of many findings is about, said as the things a person would recognise.

  A finding is recorded against whatever its stage was working on, and that is rarely
  something a person has a page for: an acquisition record, an analysis input that is a
  stream inside a container, the asset one part of a reading was held in. Each is brought
  back to the holding it belongs to, which is what a person can open and act on. Where
  nothing is held for it — a file that never became a holding, bytes that outlived their
  record, a corpus — it is said as that instead.

  ## What an answer is

    * `{:holding, work_id}` — a holding the catalogue holds, which has a page.
    * `{:arrived, inbox_path}` — a file as it arrived, which never became a holding or
      whose holding has since gone.
    * `{:in_library, root, path}` — a file in a library root, by the root's name and its
      path there. Said whether or not it became a holding, beside the holding where it
      did: the path is where the household's own tools keep the file, or where it was
      last found, and is where a person goes to look at it.
    * `{:bytes, location}` — bytes in primary storage that no record accounts for.
    * `{:corpus, name}` — one of the open data sets the deployment keeps.
    * `{:artist, musicbrainz_id}` — an artist a corpus names that the catalogue does not.
    * `{:gone, res_id}` — something the finding names that the catalogue no longer holds.

  The last is stated rather than dropped: a finding about a holding since purged still
  says what happened to it, and a list that left it out would say the finding was about
  nothing.

  ## A fixed number of queries

  A pass that could not do one thing to two hundred files records two hundred findings,
  so this asks about them together: a query per kind of subject, whatever the count.
  """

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

  @doc """
  What each finding is about, keyed by the finding's identifier, in a stable order.
  """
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

  @doc """
  What each of many digital items is to a person: the holding it belongs to, or something
  the catalogue no longer holds. Keyed by the item, in a fixed number of queries whatever
  the count.
  """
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

  # A res brought back to the holding it belongs to, where the catalogue still holds one.
  defp held(res, works, live) do
    case Map.fetch(works, res) do
      {:ok, work} -> if MapSet.member?(live, work), do: {:holding, work}, else: {:gone, res}
      :error -> {:gone, res}
    end
  end

  # The res a finding's own columns reach, before they are brought back to a work: the
  # digital item an acquisition was placed into or the finding names, and what an
  # analysis input is a stream or a part of.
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

  # What a finding's detail names as well as its subject: the releases a companion's
  # folder produced, which it could describe any of, and the series a place was taken in.
  defp named_in(detail) do
    List.wrap(detail["releases"]) ++ List.wrap(detail["serial_manifestation_id"])
  end

  # A file that never became a holding, or whose holding is gone, is said as it arrived:
  # the name the household gave it is the one thing about it still recorded.
  #
  # A file in a library root is said by its path there whatever became of it.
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

  # An analysis input is a manifestation, a stream addressed inside one, or the asset one
  # part of a reading is held in. The first is a res a work is reached from; the other two
  # are brought to the manifestation or digital item that is.
  defp carried(findings) do
    ids = findings |> Enum.map(& &1.input_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    streams =
      Repo.all(from a in Address, where: a.id in ^ids, select: {a.id, a.target_id})

    parts =
      Repo.all(from a in Asset, where: a.id in ^ids, select: {a.id, a.digital_item_id})

    Map.new(streams ++ parts)
  end
end
