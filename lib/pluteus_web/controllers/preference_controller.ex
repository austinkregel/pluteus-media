defmodule PluteusWeb.PreferenceController do
  @moduledoc "What a principal has chosen about how things are shown to them."

  use PluteusWeb, :controller

  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias PluteusWeb.Problem

  def index(conn, _params) do
    json(conn, %{"preferences" => Preferences.held_by(conn.assigns.principal.id)})
  end

  def update(conn, %{"preferences" => values}) when is_map(values) and map_size(values) > 0 do
    case unknown(values) do
      [] -> write(conn, values)
      [key | _rest] -> invalid(conn, "#{key} is not a preference")
    end
  end

  def update(conn, _params) do
    invalid(conn, "preferences names what to set, as an object of at least one key")
  end

  defp write(conn, values) do
    case Preferences.set_many(conn.assigns.principal.id, values) do
      {:ok, held} ->
        json(conn, %{"preferences" => held})

      {:error, key, changeset} ->
        refused(conn, key, changeset)
    end
  end

  defp refused(conn, key, changeset) do
    Problem.send(conn, 422, %{
      type: Problem.type("constraint"),
      title: "constraint",
      detail: detail(key, changeset),
      preference: key,
      admits: Registry.domain(key)
    })
  end

  defp detail(key, changeset) do
    case changeset.errors[:value] do
      {message, _opts} -> "#{key} #{message}"
      nil -> "#{key} cannot be set to that"
    end
  end

  defp unknown(values) do
    known = Registry.keys()

    values |> Map.keys() |> Enum.reject(&(&1 in known))
  end

  defp invalid(conn, detail) do
    Problem.send(conn, 400, %{
      type: Problem.type("invalid-request"),
      title: "invalid-request",
      detail: detail
    })
  end
end
