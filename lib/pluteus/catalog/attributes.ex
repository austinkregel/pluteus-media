defmodule Pluteus.Catalog.Attributes do
  @moduledoc "Checks attribute maps against the attributes and vocabularies a work's type names."

  import Ecto.Changeset

  alias Pluteus.Catalog.WorkTypes

  @doc "Refuses attribute keys the work's type does not name, and values outside a closed vocabulary."
  @spec only(Ecto.Changeset.t(), atom(), [String.t()]) :: Ecto.Changeset.t()
  def only(changeset, field, permitted) do
    case get_change(changeset, field) do
      nil ->
        changeset

      attributes ->
        changeset
        |> refuse_unnamed(field, attributes, permitted)
        |> refuse_unknown_values(field, attributes)
    end
  end

  defp refuse_unknown_values(changeset, field, attributes) do
    outside =
      for {attribute, value} <- Enum.sort(attributes),
          vocabulary = WorkTypes.vocabulary(attribute),
          vocabulary != nil and value not in vocabulary,
          do: {attribute, value, vocabulary}

    Enum.reduce(outside, changeset, fn {attribute, value, vocabulary}, changeset ->
      add_error(
        changeset,
        field,
        "gives #{attribute} the value #{inspect(value)}, which is not one of " <>
          Enum.join(vocabulary, ", ")
      )
    end)
  end

  defp refuse_unnamed(changeset, field, attributes, permitted) do
    case attributes |> Map.keys() |> Enum.reject(&(&1 in permitted)) |> Enum.sort() do
      [] ->
        changeset

      unnamed ->
        add_error(
          changeset,
          field,
          "names #{Enum.join(unnamed, ", ")}, which this work's type does not"
        )
    end
  end
end
