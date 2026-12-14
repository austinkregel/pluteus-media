defmodule PluteusWeb.PlatformEventController do
  @moduledoc """
  `GET /platform-events` (spec-07 §4.1) lists what happened to the holdings
  (spec-01 §11.2, spec-06 §6.4).

  Every member is shown every event, including those the System principal recorded.
  The answer is not scoped by the requesting principal.

  Spec-01 §11.3 forbids the two classes in §11.2 sharing a representation. This route
  serves only the first; the consumption class has no route, and each principal
  reaches it through its own surfaces.
  """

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

  # An event with no res names its acquisition; any other names the res (spec-01 §11.1).
  # The `kind` says which resource the `id` belongs to.
  defp subject(%{res_id: nil, acquisition_id: id}), do: %{"kind" => "acquisition", "id" => id}
  defp subject(%{res_id: id}), do: %{"kind" => "res", "id" => id}
end
