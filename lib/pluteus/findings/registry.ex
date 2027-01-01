defmodule Pluteus.Findings.Registry do
  @moduledoc "The sections findings are shown under and what each kind is grouped by."

  alias Pluteus.Registry

  @source "findings"

  @typedoc "One section: its name, its title and the kinds in it, each with the name of its grouping."
  @type section :: %{name: String.t(), title: String.t(), kinds: %{String.t() => String.t()}}

  @doc "Every section, in the order they are shown."
  @spec sections() :: [section()]
  def sections do
    for %{"name" => name, "title" => title, "kinds" => kinds} <- fetch!("sections"),
        do: %{name: name, title: title, kinds: kinds}
  end

  @doc "What each of the kinds named is grouped by, as grouping rules with the kinds under each."
  @spec groupings([String.t()]) :: [{map(), [String.t()]}]
  def groupings(kinds) do
    named =
      for %{kinds: held} <- sections(), {kind, grouping} <- held, into: %{}, do: {kind, grouping}

    kinds
    |> Enum.group_by(&Map.fetch!(named, &1))
    |> Enum.map(fn {grouping, held} -> {Map.fetch!(fetch!("groupings"), grouping), held} end)
  end

  @doc "What a cause that carries no value of its own is called."
  @spec cause!(String.t()) :: String.t()
  def cause!(cause), do: "causes" |> fetch!() |> Map.fetch!(cause)

  @doc "What an identifier scheme is called."
  @spec scheme!(String.t()) :: String.t()
  def scheme!(scheme), do: "schemes" |> fetch!() |> Map.fetch!(scheme)

  @doc "What the things an equation joined are called."
  @spec joined!(String.t()) :: String.t()
  def joined!(joined), do: "joined" |> fetch!() |> Map.fetch!(joined) |> Map.fetch!("title")

  @doc "What is joined when two things carry one identifier of each scheme."
  @spec joined_by_scheme() :: %{String.t() => String.t()}
  def joined_by_scheme do
    for {joined, %{"schemes" => schemes}} <- fetch!("joined"),
        scheme <- schemes,
        into: %{},
        do: {scheme, joined}
  end

  defp fetch!(key), do: @source |> Registry.read() |> Map.fetch!(key)
end
