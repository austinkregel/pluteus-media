defmodule PluteusWeb.PresentationController do
  @moduledoc "A derived artefact, asked for by profile name."

  use PluteusWeb, :controller

  alias Pluteus.Catalog.Res
  alias Pluteus.Lifecycle
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Asset
  alias Pluteus.Presentation.Registry
  alias PluteusWeb.Native
  alias PluteusWeb.Problem
  alias PluteusWeb.StoredBytes

  @dimensions ~w(width height size w h scale)

  def show(conn, %{"id" => id, "profile" => profile} = params) do
    kind = conn.assigns.kind

    with :ok <- no_dimensions(params),
         {:ok, declared} <- known_profile(profile),
         {:ok, ordinal} <- page(params),
         {:ok, uuid} <- identifier(id),
         {:live, %Res{kind: ^kind}} <- Lifecycle.state(uuid),
         true <- Presentation.applies?(declared, uuid) do
      answer(conn, uuid, declared, ordinal)
    else
      {:refused, detail} ->
        Problem.send(
          conn,
          400,
          Map.merge(
            %{type: Problem.type("dimension-refused"), title: "dimension refused"},
            detail
          )
        )

      {:recycled, %Res{kind: ^kind}, recycling} ->
        gone(conn, "recycled", %{restorable_until: DateTime.to_iso8601(recycling.purge_after)})

      {:purged, %Res{kind: ^kind}, tombstone} ->
        gone(conn, "purged", %{purged_at: DateTime.to_iso8601(tombstone.purged_at)})

      _absent_or_inapplicable ->
        Native.not_found(conn)
    end
  end

  defp no_dimensions(params) do
    case Enum.filter(@dimensions, &Map.has_key?(params, &1)) do
      [] ->
        :ok

      named ->
        {:refused,
         %{
           detail:
             "a presentation asset is asked for by profile name, never by dimension: " <>
               "#{Enum.join(named, ", ")} #{were(named)} refused",
           profiles: Registry.profile_names()
         }}
    end
  end

  defp were([_one]), do: "is"
  defp were(_several), do: "are"

  defp known_profile(profile) do
    case Registry.profile(profile) do
      {:ok, declared} ->
        {:ok, declared}

      :error ->
        {:refused,
         %{
           detail: "#{profile} is not a profile this deployment serves",
           profiles: Registry.profile_names()
         }}
    end
  end

  defp identifier(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> :no_such_res
    end
  end

  defp page(%{"page" => page}) do
    case Integer.parse(page) do
      {ordinal, ""} when ordinal >= 0 ->
        {:ok, ordinal}

      _not_a_page ->
        {:refused,
         %{
           detail: "#{page} is not a page: a page is a whole number from zero",
           profiles: Registry.profile_names()
         }}
    end
  end

  defp page(_whole_holding), do: {:ok, 0}

  defp answer(conn, subject_id, declared, ordinal) do
    profile = Map.fetch!(declared, "name")

    case Presentation.get(subject_id, profile, ordinal) do
      %Asset{} = held ->
        {:ok, served} = Presentation.serve(held)

        conn
        |> put_resp_header("presentation-profile", profile)
        |> StoredBytes.send_stored(served.location,
          content_type: served.media_type,
          etag: served.digest
        )

      nil ->
        awaited(conn, subject_id, profile, ordinal)
    end
  end

  defp awaited(conn, subject_id, profile, ordinal) do
    conn = put_resp_header(conn, "presentation-profile", profile)

    case Presentation.ask(subject_id, profile, ordinal) do
      :queued -> send_resp(conn, 202, "")
      :nothing_to_generate -> send_resp(conn, 204, "")
      :attempted_failed -> send_resp(conn, 204, "")
    end
  end

  defp gone(conn, type, fields) do
    Problem.send(conn, 410, Map.merge(%{type: Problem.type(type), title: type}, fields))
  end
end
