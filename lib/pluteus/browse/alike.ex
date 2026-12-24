defmodule Pluteus.Browse.Alike do
  @moduledoc "The fact that tells apart results sharing one name."

  alias Pluteus.Representation.ComposedName

  @typedoc "What a surface already knows about each result, keyed by result."
  @type facts :: %{
          names: %{Ecto.UUID.t() => String.t()},
          categories: %{Ecto.UUID.t() => String.t()},
          formats: %{Ecto.UUID.t() => String.t()},
          dates: %{Ecto.UUID.t() => String.t()},
          credited: %{Ecto.UUID.t() => [String.t()]}
        }

  @doc "The parenthetical each result sharing its name with another carries, keyed by result."
  @spec among([Ecto.UUID.t()], facts()) :: %{Ecto.UUID.t() => String.t()}
  def among(results, facts) do
    results
    |> Enum.group_by(&Map.fetch!(facts.names, &1))
    |> Enum.flat_map(fn
      {_name, [_alone]} -> []
      {_name, alike} -> told_apart(alike, facts)
    end)
    |> Map.new()
  end

  defp told_apart(alike, facts) do
    stated =
      Enum.find_value(differences(facts), fn said ->
        values = Enum.map(alike, said)

        if Enum.all?(values) and length(Enum.uniq(values)) == length(alike),
          do: Enum.zip(alike, values)
      end)

    stated || Enum.map(alike, &{&1, "no recorded difference"})
  end

  defp differences(facts) do
    [
      &kind(facts.categories[&1]),
      &facts.formats[&1],
      &facts.dates[&1],
      &credited(facts.credited[&1])
    ]
  end

  defp kind(category) do
    case ComposedName.category_noun(category) do
      nil -> nil
      noun -> String.downcase(noun)
    end
  end

  defp credited(nil), do: nil
  defp credited([]), do: nil
  defp credited(names), do: Enum.join(names, ", ")
end
