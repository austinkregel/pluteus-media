defmodule Pluteus.FindingFixtures do
  @moduledoc "Files recorded without bytes, and the findings about them."

  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  @doc "A file in a library root that is stored and not placed."
  @spec lying!(String.t(), String.t()) :: Acquisition.t()
  def lying!(root, path), do: Repo.insert!(stored(root, path))

  @doc "A file in the inbox that is stored and not placed."
  @spec arrived!(String.t()) :: Acquisition.t()
  def arrived!(path), do: Repo.insert!(stored(nil, path))

  @doc "A file in a library root placed as a holding of a category."
  @spec placed!(String.t(), String.t(), String.t()) :: Acquisition.t()
  def placed!(root, path, category), do: root |> lying!(path) |> place!(category)

  @doc "Places a stored file as a holding of a category, named after the file."
  @spec place!(Acquisition.t(), String.t()) :: Acquisition.t()
  def place!(acquisition, category) do
    name = acquisition.inbox_path |> Path.basename() |> Path.rootname()
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(name)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(manifestation.id, name)

    acquisition
    |> Ecto.Changeset.change(
      state: :placed,
      digital_item_id: item.id,
      format: "x-fmt/111",
      essence: :not_applicable,
      media_class: :text,
      category: category
    )
    |> Repo.update!()
  end

  @doc "A series whose episodes are the placed files given."
  @spec series!(String.t(), [Acquisition.t()]) :: Ecto.UUID.t()
  def series!(name, episodes) do
    {:ok, %{manifestation: series}} = Catalog.create_work(name)

    for episode <- episodes do
      %{manifestation_id: part} = Repo.get!(Catalog.DigitalItem, episode.digital_item_id)
      {:ok, _} = Catalog.add_manifestation_part(series.id, part, nil)
    end

    series.id
  end

  @doc "A finding of a kind about a file."
  @spec found!(String.t(), Acquisition.t(), map(), atom()) :: Finding.t()
  def found!(kind, %Acquisition{id: id}, detail \\ %{}, stage \\ :examine) do
    Ingest.record_finding(%{
      stage: stage,
      kind: kind,
      permanent: false,
      detail: detail,
      acquisition_id: id
    })
  end

  @doc "A picture in a library root whose kind is undecided."
  @spec picture!(String.t(), String.t()) :: Finding.t()
  def picture!(root, path) do
    found!("category_undecided", lying!(root, path), %{
      "format" => "fmt/43",
      "media_class" => "image"
    })
  end

  defp stored(root, path) do
    id = UUIDv7.generate()

    %Acquisition{
      id: id,
      root: root,
      inbox_path: path,
      inbox_directory: Acquisition.directory(path),
      location: if(root, do: "library:#{root}:#{path}", else: Ingest.location_for(id)),
      state: :stored,
      size: 1,
      digest: "0",
      digest_algorithm: "sha256",
      sample: "0",
      mtime: if(root, do: 0),
      container_tags: %{}
    }
  end
end
