defmodule Pluteus.Catalog.Distance do
  @moduledoc """
  How far an expression stands from the canonical form of its work (spec-01 §6.5).

  §6.5 leaves the measure of distance to the deployment. This one counts disagreements:
  each attribute significant for the work's type contributes one where the two values
  differ and nothing where they match.

  One rule serves every attribute, whatever its values are. Nearness is not measured: an
  aspect ratio of 1.78 is as far from 1.85 as from 2.35.

  **An attribute only one level carries contributes nothing.** A work with no recorded
  aspect ratio does not disagree with an expression that has one.

  The ordering is independent of any query and deterministic (§7.4).
  """

  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Work

  @doc """
  How many of a work's significant attributes an expression differs from it on.

  `significant` is the attribute set the work's type names, read by the caller from the
  registry. Attributes the type does not name are not part of the measure.
  """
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

  @doc """
  A work's expressions, nearest the canonical form first.

  Ties break on the identifier, which is time-ordered (§4.1), so the ordering is total.

  A work with no representative attributes puts every expression at distance zero, so the
  order is by identifier alone.
  """
  @spec order([Expression.t()], Work.t(), [String.t()]) :: [Expression.t()]
  def order(expressions, %Work{} = work, significant) do
    Enum.sort_by(expressions, &{of(work, &1, significant), &1.id})
  end
end
