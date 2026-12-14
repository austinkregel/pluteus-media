defmodule Pluteus.Catalog.Refinements do
  @moduledoc """
  The association refinements this release ships.

  LRM-R33 (a res to a place) and LRM-R35 (a res to a time-span) are declared at res
  level and are many-to-many. The registry carries the refinements this deployment
  writes and no others. Refinements are seed data: a release adds one.

  A relation written without a refinement cannot be classified afterwards.
  `Pluteus.Catalog.associate/3` refuses a name this registry does not hold.
  """

  alias Pluteus.Registry

  @doc """
  Every refinement name a release may write.
  """
  @spec names() :: [String.t()]
  def names, do: Enum.map(all(), & &1["name"])

  @doc """
  Every refinement, with the relation it refines and the document that cites it.
  """
  @spec all() :: [map()]
  def all, do: Registry.read("refinements") |> Map.fetch!("refinements")

  @doc """
  The relation a refinement refines.

  Raises ArgumentError where the name is not one this release ships.
  """
  @spec relation(String.t()) :: String.t()
  def relation(name) do
    case Enum.find(all(), &(&1["name"] == name)) do
      %{"relation" => relation} -> relation
      nil -> raise ArgumentError, unknown(name)
    end
  end

  @doc """
  Whether this release ships a refinement by that name.
  """
  @spec known?(String.t()) :: boolean()
  def known?(name), do: name in names()

  @doc """
  A refinement's own name, asserting this release ships it.

  Raises ArgumentError where the registry does not carry the name.
  """
  @spec name!(String.t()) :: String.t()
  def name!(name) do
    if known?(name), do: name, else: raise(ArgumentError, unknown(name))
  end

  @doc """
  The message for a name this release does not ship, listing the names it does.
  """
  @spec unknown(String.t()) :: String.t()
  def unknown(name) do
    "#{inspect(name)} is not an association refinement this release ships. " <>
      "A relation recorded without one cannot be classified afterwards, so nothing " <>
      "is written. The names are: #{Enum.join(names(), ", ")}."
  end

  @doc """
  Every refinement of one relation.
  """
  @spec of_relation(String.t()) :: [String.t()]
  def of_relation(relation) do
    for %{"name" => name, "relation" => ^relation} <- all(), do: name
  end
end
