defmodule Pluteus.Operations.Subjects do
  @moduledoc "What jobs worked on: the file, the holding it belongs to, or the corpus."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Analysis.Source
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Association
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Affects
  alias Pluteus.Repo
  alias Pluteus.Storage

  @type subject ::
          {:file, Path.t(), Ecto.UUID.t() | nil}
          | {:image, profile :: String.t(), Ecto.UUID.t()}
          | {:corpus, String.t(), file :: String.t() | nil}
          | :gone
          | :everything

  @doc "Whether a worker's jobs each work on one file."
  @spec files?(String.t()) :: boolean()
  def files?(worker), do: worker in ~w(Pluteus.Workers.AnalyseInput Pluteus.Workers.VerifyAsset)

  @doc "What each job of a worker worked on, by the job's identifier, a file or an image with its work."
  @spec of(String.t(), [%{id: integer(), args: map()}]) :: %{integer() => subject()}
  def of("Pluteus.Workers.AnalyseInput", jobs) do
    inputs = Enum.map(jobs, & &1.args["input_id"])
    items = items_of(inputs)
    by_item = files_by_item(Map.values(items))

    files =
      for {input, item} <- items, file = by_item[item], into: %{}, do: {input, {file, item}}

    filed(jobs, "input_id", Map.merge(files, files_by_asset(inputs)))
  end

  def of("Pluteus.Workers.VerifyAsset", jobs),
    do: filed(jobs, "asset_id", files_by_asset(Enum.map(jobs, & &1.args["asset_id"])))

  def of("Pluteus.Workers.GeneratePresentationAsset", jobs) do
    works = jobs |> Enum.map(& &1.args["subject_id"]) |> Enum.uniq() |> works()

    Map.new(jobs, fn %{id: id, args: %{"subject_id" => subject, "profile" => profile}} ->
      {id, if(work = works[subject], do: {:image, profile, work}, else: :gone)}
    end)
  end

  def of(worker, jobs)
      when worker in ~w(Pluteus.Workers.FetchCorpusFile Pluteus.Workers.ImportCorpus) do
    Map.new(jobs, fn %{id: id, args: %{"corpus" => corpus} = args} ->
      {id, {:corpus, corpus, args["file"]}}
    end)
  end

  def of("Pluteus.Workers.AdoptSighted", jobs), do: Map.new(jobs, &{&1.id, :everything})

  defp filed(jobs, argument, files) do
    works = files |> Map.values() |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> works()

    Map.new(jobs, fn %{id: id, args: args} ->
      case files[args[argument]] do
        {path, item} -> {id, {:file, path, works[item]}}
        nil -> {id, :gone}
      end
    end)
  end

  defp works(res_ids) do
    for {res, {:holding, work}} <- Affects.items(res_ids), into: %{}, do: {res, work}
  end

  defp files_by_asset(asset_ids) do
    Map.new(
      Repo.all(
        from a in Asset,
          left_join: q in Acquisition,
          on: q.id == a.id,
          where: a.id in ^asset_ids,
          select: {a.id, a.location, q.inbox_path, a.digital_item_id}
      ),
      fn {id, location, inbox_path, item} -> {id, {path(location, inbox_path), item}} end
    )
  end

  defp files_by_item(items) do
    Map.new(
      Repo.all(
        from q in Acquisition,
          where: q.digital_item_id in ^items,
          order_by: [asc: q.state == :placed, asc: q.id],
          select: {q.digital_item_id, q.location, q.inbox_path}
      ),
      fn {item, location, inbox_path} -> {item, path(location, inbox_path)} end
    )
  end

  defp path(location, inbox_path) do
    cond do
      Storage.library?(location) ->
        {root, path} = Storage.library_name_and_path!(location)
        Path.join(root, path)

      inbox_path ->
        Path.join("inbox", inbox_path)

      true ->
        Path.join("storage", location)
    end
  end

  defp items_of(input_ids) do
    addressed =
      Repo.all(from a in Address, where: a.id in ^input_ids, select: {a.id, a.target_id})

    extents =
      Repo.all(
        from l in Association,
          join: a in Address,
          on: a.id == l.subject_id,
          where: l.object_id in ^input_ids and l.refinement == "extent-of",
          select: {l.object_id, a.target_id}
      )

    manifestations =
      input_ids |> Map.new(&{&1, &1}) |> Map.merge(Map.new(addressed ++ extents))

    sources =
      Map.new(
        Repo.all(
          from s in Source,
            where: s.manifestation_id in ^Map.values(manifestations),
            select: {s.manifestation_id, s.digital_item_id}
        )
      )

    for {input, manifestation} <- manifestations,
        item = sources[manifestation],
        into: %{},
        do: {input, item}
  end
end
