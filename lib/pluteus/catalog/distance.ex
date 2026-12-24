defmodule Pluteus.Catalog.Distance do
  @moduledoc "How far an expression stands from the canonical form of its work."

  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Work

  @doc "How many of a work's significant attributes an expression differs from it on."
  @spec of(Work.t(), Expression.t(), [String.t()]) :: non_neg_integer()
  def of(%Work{} = work, %Expression{} = expression, significant) do
    Enum.count(significant, &differs?(work, expression, &1))
  end

  defp differs?(work, expression, attribute) do
    case {Map.fetch(work.representative_attributes, attribute),
          Map.fetch(expression.significant_attributes, attribute)} do
      {{:ok, canonical}, {:ok, value}} -> canonical != value
      _one_level_or_neither -> false
    end
  end

  @doc "A work's expressions, nearest the canonical form first."
  @spec order([Expression.t()], Work.t(), [String.t()]) :: [Expression.t()]
  def order(expressions, %Work{} = work, significant) do
    Enum.sort_by(expressions, &{of(work, &1, significant), &1.id})
  end
end
