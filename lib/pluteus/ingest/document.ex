defmodule Pluteus.Ingest.Document do
  @moduledoc "Reads a metadata document's fields as embedded tags."

  alias Pluteus.Xml

  @typedoc "Why a document could not be read."
  @type refusal :: Xml.refusal()

  @doc "The fields a document's root carries, keyed as a container's tags are, and the first of any repeated."
  @spec fields(binary()) :: {:ok, %{optional(String.t()) => String.t()}} | {:error, refusal()}
  def fields(bytes) when is_binary(bytes) do
    case Xml.read(bytes, &accumulate/3, %{depth: 0, field: nil, text: [], fields: %{}}) do
      {:ok, %{fields: fields}} -> {:ok, fields}
      {:error, _refusal} = refused -> refused
    end
  end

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
