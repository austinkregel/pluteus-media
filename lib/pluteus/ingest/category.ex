defmodule Pluteus.Ingest.Category do
  @moduledoc "The category of a file, decided from its evidence."

  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.Streams
  alias Pluteus.Library

  @typedoc "What examination decided: the category, the fields the documents around the file stated, and the companion kind of a note."
  @type examined :: %{
          required(:category) => String.t() | nil,
          required(:container_tags) => %{String.t() => String.t()},
          optional(:media_class) => :companion,
          optional(:companion_kind) => String.t()
        }

  @doc "The category a file's evidence decides, with the fields that evidence carried."
  @spec decide(map(), Sidecar.lying_in(), String.t()) ::
          examined() | {:error, {String.t(), map()}}
  def decide(%{companion_kind: kind} = _identified, _lying_in, _relative) when is_binary(kind),
    do: %{category: Registry.companion_category(kind), container_tags: %{}}

  def decide(identified, lying_in, relative) do
    if Registry.note_format?(identified.format) and Sidecar.with_a_video?(lying_in, relative) do
      kind = Registry.note_kind()

      %{
        category: Registry.companion_category(kind),
        media_class: :companion,
        companion_kind: kind,
        container_tags: %{}
      }
    else
      with {:ok, beside} <- Sidecar.evidence(lying_in, relative),
           do: weighed(identified, beside, lying_in, relative)
    end
  end

  defp weighed(%{media_class: class} = identified, beside, lying_in, relative) do
    %{
      category:
        from_tags(class, Streams.tags(identified.probe)) ||
          from_tags(class, identified.container_tags) ||
          beside.category ||
          filed_as(lying_in, relative, class) ||
          Registry.category_from_format(identified.format) ||
          Registry.category_from_class(class),
      container_tags: Map.merge(beside.fields, identified.container_tags)
    }
  end

  defp from_tags(class, tags), do: Registry.category_from_tags(class, tags)

  defp filed_as(lying_in, relative, class) do
    case Registry.path_evidence(root_name(lying_in), relative, class) do
      nil -> nil
      stated -> stated.category
    end
  end

  defp root_name(%Library.Root{name: name}), do: name
  defp root_name(inbox) when is_binary(inbox), do: nil
end
