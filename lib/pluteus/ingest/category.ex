defmodule Pluteus.Ingest.Category do
  @moduledoc "The category of a file, decided from its evidence."

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Registry
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Ingest.Streams
  alias Pluteus.Library

  @unsaid %{said_kind: nil, said_by: nil, said_at: nil}

  @typedoc "What examination decided: the category, the fields the documents around the file stated, and the kind of a companion."
  @type examined :: %{
          required(:category) => String.t() | nil,
          required(:container_tags) => %{String.t() => String.t()},
          optional(:media_class) => :companion,
          optional(:companion_kind) => String.t(),
          optional(:said_kind) => nil,
          optional(:said_by) => nil,
          optional(:said_at) => nil
        }

  @doc "The category a file's evidence decides, with the fields that evidence carried."
  @spec decide(Acquisition.t(), map(), Sidecar.lying_in()) ::
          examined() | {:error, {String.t(), map()}}
  def decide(%Acquisition{said_kind: nil, inbox_path: relative}, identified, lying_in),
    do: from_evidence(identified, lying_in, relative)

  def decide(%Acquisition{said_kind: said, inbox_path: relative}, identified, lying_in) do
    if said in Registry.said_kinds(identified.media_class),
      do: as_said(said, identified, lying_in, relative),
      else: unsaid(from_evidence(identified, lying_in, relative))
  end

  defp as_said(said, identified, lying_in, relative) do
    if said in Registry.companion_kinds() do
      companion(said)
    else
      with {:ok, beside} <- Sidecar.evidence(lying_in, relative),
           do: %{category: said, container_tags: fields(beside, identified)}
    end
  end

  defp unsaid({:error, _undecidable} = undecided), do: undecided
  defp unsaid(decided), do: Map.merge(decided, @unsaid)

  defp from_evidence(%{companion_kind: kind}, _lying_in, _relative) when is_binary(kind),
    do: %{category: Registry.companion_category(kind), container_tags: %{}}

  defp from_evidence(identified, lying_in, relative) do
    if Registry.note_format?(identified.format) and Sidecar.with_a_video?(lying_in, relative) do
      companion(Registry.note_kind())
    else
      with {:ok, beside} <- Sidecar.evidence(lying_in, relative),
           do: weighed(identified, beside, lying_in, relative)
    end
  end

  defp companion(kind) do
    %{
      category: Registry.companion_category(kind),
      media_class: :companion,
      companion_kind: kind,
      container_tags: %{}
    }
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
      container_tags: fields(beside, identified)
    }
  end

  defp fields(beside, identified), do: Map.merge(beside.fields, identified.container_tags)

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
