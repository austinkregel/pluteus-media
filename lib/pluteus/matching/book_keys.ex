defmodule Pluteus.Matching.BookKeys do
  @moduledoc "The ISBNs a book carries, from its package document and metadata companions."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Isbn
  alias Pluteus.Matching.Registry
  alias Pluteus.Publication
  alias Pluteus.Repo
  alias Pluteus.Storage

  @corpus "open_library"
  @scheme "isbn"

  @package_ceiling 2_000_000

  @typedoc "Why a holding's identifiers cannot be keyed, as a finding's kind and detail."
  @type unkeyable :: {String.t(), map()}

  @doc "The ISBNs a book carries, by scheme, in thirteen-digit form and distinct."
  @spec carried(Acquisition.t(), String.t(), Ecto.UUID.t()) ::
          {:ok, %{String.t() => [String.t()]}} | {:error, unkeyable()}
  def carried(%Acquisition{} = acquisition, location, manifestation) do
    keys = Registry.package_keys!(@corpus)

    with {:ok, own} <- own(acquisition, location, keys),
         {:ok, beside} <- beside(manifestation, keys) do
      (own ++ beside)
      |> Enum.filter(&claims?(&1, keys))
      |> formed(keys)
    end
  end

  defp own(acquisition, location, keys) do
    if acquisition.format in keys.formats do
      case Publication.identifiers(location) do
        {:ok, identifiers} -> {:ok, identifiers}
        {:error, refusal} -> {:error, unreadable(refusal)}
      end
    else
      {:ok, []}
    end
  end

  defp beside(manifestation, keys) do
    companions = Catalog.associated(manifestation, Place.companion_link("metadata"))

    Repo.all(
      from s in Asset,
        join: a in Acquisition,
        on: a.id == s.id,
        join: d in DigitalItem,
        on: d.id == a.digital_item_id,
        where: d.manifestation_id in ^companions,
        where: fragment("regexp_replace(?, '^.*/', '')", a.inbox_path) in ^keys.companions,
        order_by: s.id,
        select: {s.location, a.inbox_path}
    )
    |> Enum.reduce_while({:ok, []}, fn {location, inbox_path}, {:ok, read} ->
      case companion(location, Path.basename(inbox_path)) do
        {:ok, identifiers} -> {:cont, {:ok, read ++ identifiers}}
        {:error, _unkeyable} = refused -> {:halt, refused}
      end
    end)
  end

  defp companion(location, name) do
    bytes = Storage.leading(location, @package_ceiling + 1)

    if byte_size(bytes) > @package_ceiling do
      {:error, {"package_unreadable", %{"entry" => name, "larger_than" => @package_ceiling}}}
    else
      case Publication.package_identifiers(bytes, name) do
        {:ok, identifiers} -> {:ok, identifiers}
        {:error, {:unreadable, ^name, {:not_a_package, _root}}} -> {:ok, []}
        {:error, refusal} -> {:error, unreadable(refusal)}
      end
    end
  end

  defp unreadable(refusal), do: {"package_unreadable", FindingWords.cause(refusal)}

  defp claims?(%{value: value, scheme: scheme, types: types}, keys) do
    named?(scheme, keys.schemes) or
      Enum.any?(types, fn {list, code} -> code in Map.get(keys.identifier_types, list, []) end) or
      prefixed(value, keys.prefixes) != nil or
      Isbn.claims_13?(value, keys.bare_prefixes)
  end

  defp named?(nil, _schemes), do: false
  defp named?(scheme, schemes), do: String.downcase(scheme) in schemes

  defp prefixed(value, prefixes) do
    lowered = String.downcase(value)

    Enum.find_value(prefixes, fn prefix ->
      if String.starts_with?(lowered, prefix),
        do: binary_part(value, byte_size(prefix), byte_size(value) - byte_size(prefix))
    end)
  end

  defp formed(claimed, keys) do
    {formed, malformed} =
      claimed
      |> Enum.map(fn %{value: value} ->
        {value, value |> prefixed(keys.prefixes) |> Kernel.||(value) |> Isbn.form()}
      end)
      |> Enum.split_with(fn {_value, formed} -> formed != :malformed end)

    distinct = formed |> Enum.map(fn {_value, {:ok, isbn}} -> isbn end) |> Enum.uniq()

    cond do
      malformed != [] ->
        {:error,
         {"identifier_malformed",
          %{"scheme" => @scheme, "values" => Enum.map(malformed, &elem(&1, 0))}}}

      match?([_, _ | _], distinct) and not Registry.several?(@scheme) ->
        {:error, {"identifiers_contradict", %{"scheme" => @scheme, "values" => distinct}}}

      distinct == [] ->
        {:ok, %{}}

      true ->
        {:ok, %{@scheme => distinct}}
    end
  end
end
