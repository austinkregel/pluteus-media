defmodule Pluteus.Ingest.Category do
  @moduledoc """
  The category of a file, decided from its evidence (spec-04 §6.3).

  The first of these that states a category is the answer, nearest first:

    1. Tags in the file's streams or container.
    2. A document a media manager wrote beside the file.
    3. The directory the file is filed in.
    4. The file's format, which applies to every file of that format.
    5. The broad class, where the registry maps it to a category.

  When none of them states a category, the category is `nil`, and the file is not
  taken (spec-04 §4.3). A person's correction outranks an automatic assignment
  (spec-04 §6.2).

  A companion's category is its kind (spec-04 §4.6), which identification establishes
  from the file itself.

  This runs while the file is where it was put: in the inbox before it is moved
  (§4.3), or in the library root it is adopted into (§4.8).
  """

  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.Streams

  @typedoc """
  What examination decided: the category, where anything stated one, and everything the
  documents around the file stated, which placement reads after the file has left them.
  """
  @type examined :: %{category: String.t() | nil, container_tags: %{String.t() => String.t()}}

  @doc """
  The category a file's evidence decides, with the fields that evidence carried.

  `identified` is what `Pluteus.Ingest.Identify` read from the bytes; `lying_in` — the
  inbox's path or the library root — and `relative` are where the file lies.

  Answers an error, as the kind and the detail of a finding, where a document describing
  the file cannot be read.
  """
  @spec decide(map(), Sidecar.lying_in(), String.t()) ::
          examined() | {:error, {String.t(), map()}}
  def decide(%{companion_kind: kind} = _identified, _lying_in, _relative) when is_binary(kind),
    do: %{category: Registry.companion_category(kind), container_tags: %{}}

  def decide(identified, lying_in, relative) do
    with {:ok, beside} <- Sidecar.evidence(lying_in, relative),
         do: weighed(identified, beside, relative)
  end

  defp weighed(%{media_class: class} = identified, beside, relative) do
    %{
      category:
        from_tags(class, Streams.tags(identified.probe)) ||
          from_tags(class, identified.container_tags) ||
          beside.category ||
          filed_as(relative, class) ||
          Registry.category_from_format(identified.format) ||
          Registry.category_from_class(class),
      container_tags: Map.merge(beside.fields, identified.container_tags)
    }
  end

  defp from_tags(class, tags), do: Registry.category_from_tags(class, tags)

  defp filed_as(relative, class) do
    case Registry.path_evidence(relative, class) do
      nil -> nil
      stated -> stated.category
    end
  end
end
