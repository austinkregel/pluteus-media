defmodule Pluteus.Ingest.Container do
  @moduledoc "Separates what a container holds into its content and the documents that describe it."

  alias Pluteus.Archive
  alias Pluteus.Ingest.Document
  alias Pluteus.Ingest.Registry
  alias Pluteus.Storage

  @typedoc "A container's entries divided, and the embedded tags its documents state."
  @type t :: %{
          content: [String.t()],
          documents: [String.t()],
          tags: %{optional(String.t()) => String.t()}
        }

  @typedoc "Why a container could not be read."
  @type refusal :: Archive.refusal() | {:document_unreadable, String.t(), term()}

  @doc "What the container holds, divided, with the fields its documents state."
  @spec read(String.t()) :: {:ok, t()} | {:error, refusal()}
  def read(location), do: location |> Storage.path() |> read_file()

  @doc "What the container holds, read from a file at a path rather than at a location."
  @spec read_file(Path.t()) :: {:ok, t()} | {:error, refusal()}
  def read_file(path) do
    with {:ok, entries} <- Archive.entries_file(path) do
      divide(path, entries)
    end
  end

  defp divide(path, entries) do
    {candidates, rest} = Enum.split_with(entries, &Registry.container_candidate?/1)

    with {:ok, documents, tags} <- documents(path, candidates) do
      {:ok,
       %{
         content: rest ++ (candidates -- documents),
         documents: documents,
         tags: tags
       }}
    end
  end

  defp documents(path, candidates) do
    Enum.reduce_while(candidates, {:ok, [], %{}}, fn candidate, {:ok, named, tags} ->
      case classify(path, candidate) do
        {:document, fields} ->
          {:cont, {:ok, named ++ [candidate], Map.merge(fields, tags)}}

        :content ->
          {:cont, {:ok, named, tags}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp classify(path, entry) do
    case Archive.read_file(path, entry, Registry.container_document_ceiling()) do
      {:ok, bytes} -> interpret(entry, bytes)
      {:error, refusal} -> {:error, {:document_unreadable, entry, refusal}}
    end
  end

  defp interpret(entry, bytes) do
    if Registry.container_document?(bytes) do
      case Document.fields(bytes) do
        {:ok, fields} -> {:document, fields}
        {:error, refusal} -> {:error, {:document_unreadable, entry, refusal}}
      end
    else
      :content
    end
  end
end
