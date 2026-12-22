defmodule Pluteus.Catalog.Refinements do
  @moduledoc "The association refinements this release ships."

  alias Pluteus.Registry

  @doc "Every refinement name a release may write."
  @spec names() :: [String.t()]
  def names, do: Enum.map(all(), & &1["name"])

  @doc "Every refinement the registry holds."
  @spec all() :: [map()]
  def all, do: Registry.read("refinements") |> Map.fetch!("refinements")

  @doc "The relation a refinement refines."
  @spec relation(String.t()) :: String.t()
  def relation(name) do
    case Enum.find(all(), &(&1["name"] == name)) do
      %{"relation" => relation} -> relation
      nil -> raise ArgumentError, unknown(name)
    end
  end

  @doc "Whether this release ships a refinement by that name."
  @spec known?(String.t()) :: boolean()
  def known?(name), do: name in names()

  @doc "A refinement's own name, asserting this release ships it."
  @spec name!(String.t()) :: String.t()
  def name!(name) do
    if known?(name), do: name, else: raise(ArgumentError, unknown(name))
  end

  @doc "The message for a name this release does not ship, listing the names it does."
  @spec unknown(String.t()) :: String.t()
  def unknown(name) do
    "#{inspect(name)} is not an association refinement this release ships. " <>
      "A relation recorded without one cannot be classified afterwards, so nothing " <>
      "is written. The names are: #{Enum.join(names(), ", ")}."
  end

  @doc "Every refinement of one relation."
  @spec of_relation(String.t()) :: [String.t()]
  def of_relation(relation) do
    for %{"name" => name, "relation" => ^relation} <- all(), do: name
  end
end
