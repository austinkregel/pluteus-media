defmodule Pluteus.Ingest.Document do
  @moduledoc """
  Reads a metadata document's fields as embedded tags (spec-04 §5, §6.3).

  The document comes from the inbox and is untrusted input (spec-04 §11). `Pluteus.Xml`
  handles untrusted documents. This module builds no tree. It keeps a flat map of the
  root's own fields, which is all §6.3 reads.

  No schema or field vocabulary is applied. A field is whatever the root carries, named as
  the document names it. §6.3 decides what it means. A root that carries structure rather
  than a value contributes no fields.
  """

  alias Pluteus.Xml

  @typedoc """
  Why a document could not be read.
  """
  @type refusal :: Xml.refusal()

  @doc """
  The fields a document's root carries, keyed as `Pluteus.Ingest.Streams.tags/1` keys a
  container's: folded to lower case and NFC, so a document and a container that name the
  same field name it the same way.

  A field appearing more than once keeps the first, which is the one a reader of the
  document would see first.
  """
  @spec fields(binary()) :: {:ok, %{optional(String.t()) => String.t()}} | {:error, refusal()}
  def fields(bytes) when is_binary(bytes) do
    case Xml.read(bytes, &accumulate/3, %{depth: 0, field: nil, text: [], fields: %{}}) do
      {:ok, %{fields: fields}} -> {:ok, fields}
      {:error, _refusal} = refused -> refused
    end
  end

  # The root is depth 1; its children at depth 2 are fields. Opening an element deeper than
  # that clears the enclosing field, so a field holding elements contributes nothing.
  defp accumulate({:startElement, _uri, name, _qname, _attributes}, _location, state) do
    depth = state.depth + 1

    cond do
      depth == 2 -> %{state | depth: depth, field: folded(name), text: []}
      depth > 2 -> %{state | depth: depth, field: nil, text: []}
      true -> %{state | depth: depth}
    end
  end

  defp accumulate({:endElement, _uri, _name, _qname}, _location, state) do
    state = record(state)

    %{state | depth: state.depth - 1, field: nil, text: []}
  end

  defp accumulate({:characters, written}, _location, %{field: field} = state)
       when not is_nil(field),
       do: %{state | text: [to_string(written) | state.text]}

  defp accumulate(_event, _location, state), do: state

  defp record(%{depth: 2, field: field} = state) when not is_nil(field) do
    value = state.text |> Enum.reverse() |> Enum.join() |> String.trim()

    if value == "" or Map.has_key?(state.fields, field),
      do: state,
      else: %{state | fields: Map.put(state.fields, field, normalized(value))}
  end

  defp record(state), do: state

  defp folded(name), do: name |> to_string() |> String.downcase() |> String.normalize(:nfc)

  defp normalized(value), do: String.normalize(value, :nfc)
end
