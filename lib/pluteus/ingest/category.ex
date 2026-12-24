defmodule Pluteus.Ingest.Category do
  @moduledoc "The category of a file, decided from its evidence."

  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.Streams

  @typedoc "What examination decided: the category and the fields the documents around the file stated."
  @type examined :: %{category: String.t() | nil, container_tags: %{String.t() => String.t()}}

  @doc "The category a file's evidence decides, with the fields that evidence carried."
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
