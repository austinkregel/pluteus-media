defmodule Pluteus.Catalog.WorkTypes do
  @moduledoc """
  Which attributes are significant per category of work (spec-01 §6.5, §17).

  These are the attributes LRM §5.6 requires the implementation to name, from the table
  in §6.5. They measure distance from the canonical form, and order competing
  expressions of one work (§8.6).

  A work's type is its own categorization scheme ([ANNEX-A] §A.9, LRM §4.2.3).
  `of_category/1` maps a placement category onto a type as a default, which a member
  may correct (spec-04 §6.2).

  Three types correspond to no category placement produces. They are reached only by a
  member's correction.
  """

  alias Pluteus.Registry

  @source "work_types"

  @doc """
  The categorization scheme a work's type is recorded under.
  """
  @spec scheme() :: String.t()
  def scheme, do: "https://pluteus.invalid/schemes/work-type"

  @doc """
  Every type of work the registry names.
  """
  @spec all() :: [String.t()]
  def all, do: registry() |> Map.fetch!("work_types") |> Map.keys() |> Enum.sort()

  @doc """
  The attributes that are significant for a type of work.

  Raises where the registry does not name the type.
  """
  @spec attributes(String.t()) :: [String.t()]
  def attributes(type) do
    registry() |> Map.fetch!("work_types") |> Map.fetch!(type) |> Map.fetch!("attributes")
  end

  @doc """
  Where a type's attributes come from: LRM, or authored here.
  """
  @spec source(String.t()) :: String.t()
  def source(type) do
    registry() |> Map.fetch!("work_types") |> Map.fetch!(type) |> Map.fetch!("source")
  end

  @doc """
  The attributes of a type that are authored here rather than taken from LRM: every one
  of an authored row's, and on an LRM row whichever it names as authored beside LRM's own.
  """
  @spec authored(String.t()) :: [String.t()]
  def authored(type) do
    row = registry() |> Map.fetch!("work_types") |> Map.fetch!(type)

    case row do
      %{"source" => "authored", "attributes" => attributes} -> attributes
      %{"authored" => authored} -> authored
      %{} -> []
    end
  end

  @doc """
  The values an attribute may take, or nil where its values are not a closed set.
  """
  @spec vocabulary(String.t()) :: [String.t()] | nil
  def vocabulary(attribute) do
    registry() |> Map.fetch!("vocabularies") |> Map.drop(["for"]) |> Map.get(attribute)
  end

  @doc """
  The type of work a category of work belongs to.

  Raises where the registry does not map the category. Categories come from evidence or
  the broad class (spec-04 §6.3).
  """
  @spec of_category(String.t()) :: String.t()
  def of_category(category), do: registry() |> Map.fetch!("of_category") |> Map.fetch!(category)

  @doc """
  Every category of work the registry maps.
  """
  @spec categories() :: [String.t()]
  def categories, do: registry() |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  defp registry, do: Registry.read(@source)
end
