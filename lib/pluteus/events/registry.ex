defmodule Pluteus.Events.Registry do
  @moduledoc "The event type vocabulary, by class: consumption or platform."

  alias Pluteus.Registry

  @source "events"

  @doc "Every type in a class, which is :consumption or :platform."
  @spec types(:consumption | :platform) :: [String.t()]
  def types(class) when class in [:consumption, :platform] do
    registry() |> Map.fetch!(to_string(class)) |> Enum.map(&Map.fetch!(&1, "name"))
  end

  @doc "Whether a type belongs to a class."
  @spec in_class?(String.t(), :consumption | :platform) :: boolean()
  def in_class?(type, class), do: type in types(class)

  defp registry, do: Registry.read(@source)
end
