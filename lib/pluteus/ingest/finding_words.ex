defmodule Pluteus.Ingest.FindingWords do
  @moduledoc """
  What each kind of finding is said as: a heading, what was being attempted, what
  happened, and what may be done about it (the findings registry).

  A kind the registry does not name raises rather than being said as its raw name: a
  finding a person cannot read is a finding nobody acts on, and a stage that records a new
  kind has to say what it means before the surface can show it.
  """

  alias Pluteus.Ingest.Finding
  alias Pluteus.Registry

  @source "findings"

  @typedoc "A finding as the surface says it."
  @type words :: %{
          title: String.t(),
          attempted: String.t(),
          happened: String.t(),
          remedy: String.t()
        }

  @doc """
  How a finding is said. The remedy is the one for the stage it was recorded at, where its
  kind is recorded at more than one.
  """
  @spec of(Finding.t()) :: words()
  def of(%Finding{kind: kind, stage: stage}) do
    said = kind!(kind)

    %{
      title: Map.fetch!(said, "title"),
      attempted: Map.fetch!(said, "attempted"),
      happened: Map.fetch!(said, "happened"),
      remedy: said |> Map.fetch!("remedy") |> at_stage(kind, stage) |> remedy!()
    }
  end

  @doc """
  Every kind the registry says.
  """
  @spec kinds() :: [String.t()]
  def kinds, do: registry() |> Map.fetch!("of_kind") |> Map.keys() |> Enum.sort()

  defp at_stage(remedy, _kind, _stage) when is_binary(remedy), do: remedy

  defp at_stage(by_stage, kind, stage) when is_map(by_stage) do
    case Map.fetch(by_stage, Atom.to_string(stage)) do
      {:ok, remedy} ->
        remedy

      :error ->
        raise ArgumentError,
              "the findings registry says what may be done about #{kind} at " <>
                "#{Enum.join(Map.keys(by_stage), ", ")}, and it was recorded at #{stage}"
    end
  end

  defp kind!(kind) do
    case Map.fetch(Map.fetch!(registry(), "of_kind"), kind) do
      {:ok, said} ->
        said

      :error ->
        raise ArgumentError,
              "#{inspect(kind)} is a kind of finding the findings registry does not say"
    end
  end

  defp remedy!(name), do: registry() |> Map.fetch!("remedies") |> Map.fetch!(name)

  defp registry, do: Registry.read(@source)
end
