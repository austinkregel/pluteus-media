defmodule Pluteus.Catalog.WorkTypes do
  @moduledoc "Which attributes are significant per category of work."

  alias Pluteus.Registry

  @source "work_types"

  @doc "The categorization scheme a work's type is recorded under."
  @spec scheme() :: String.t()
  def scheme, do: "https://pluteus.invalid/schemes/work-type"

  @doc "Every type of work the registry names."
  @spec all() :: [String.t()]
  def all, do: registry() |> Map.fetch!("work_types") |> Map.keys() |> Enum.sort()

  @doc "The attributes that are significant for a type of work."
  @spec attributes(String.t()) :: [String.t()]
  def attributes(type) do
    registry() |> Map.fetch!("work_types") |> Map.fetch!(type) |> Map.fetch!("attributes")
  end

  @doc "Where a type's attributes come from: LRM, or authored here."
  @spec source(String.t()) :: String.t()
  def source(type) do
    registry() |> Map.fetch!("work_types") |> Map.fetch!(type) |> Map.fetch!("source")
  end

  @doc "The attributes of a type that are authored here rather than taken from LRM."
  @spec authored(String.t()) :: [String.t()]
  def authored(type) do
    row = registry() |> Map.fetch!("work_types") |> Map.fetch!(type)

    case row do
      %{"source" => "authored", "attributes" => attributes} -> attributes
      %{"authored" => authored} -> authored
      %{} -> []
    end
  end

  @doc "The values an attribute may take, or nil where its values are not a closed set."
  @spec vocabulary(String.t()) :: [String.t()] | nil
  def vocabulary(attribute) do
    registry() |> Map.fetch!("vocabularies") |> Map.drop(["for"]) |> Map.get(attribute)
  end

  @doc "The type of work a category of work belongs to."
  @spec of_category(String.t()) :: String.t()
  def of_category(category), do: registry() |> Map.fetch!("of_category") |> Map.fetch!(category)

  @doc "Every category of work the registry maps."
  @spec categories() :: [String.t()]
  def categories, do: registry() |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  defp registry, do: Registry.read(@source)
end
