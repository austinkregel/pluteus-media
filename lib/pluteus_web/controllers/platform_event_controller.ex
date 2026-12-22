defmodule PluteusWeb.PlatformEventController do
  @moduledoc "Lists what happened to the holdings, for every member."

  use PluteusWeb, :controller

  alias Pluteus.PlatformEvents
  alias PluteusWeb.Native

  def index(conn, params) do
    case Native.limit(params["limit"]) do
      {:ok, limit} ->
        json(conn, %{"platform_events" => Enum.map(PlatformEvents.all(limit), &of/1)})

      {:error, detail} ->
        Native.invalid(conn, detail)
    end
  end

  defp of(event) do
    %{
      "id" => event.id,
      "type" => event.type,
      "subject" => subject(event),
      "recorded_by" => event.recorded_by,
      "occurred_at" => event.occurred_at
    }
  end

  defp subject(%{res_id: nil, acquisition_id: id}), do: %{"kind" => "acquisition", "id" => id}
  defp subject(%{res_id: id}), do: %{"kind" => "res", "id" => id}
end
