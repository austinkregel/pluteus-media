defmodule PluteusWeb.SubsonicScanningTest do
  @moduledoc "Library scan status and start on OpenSubsonic."

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Jobs.Repo, as: JobsRepo
  alias Pluteus.MusicFixtures
  alias Pluteus.Workers.AdoptFromLibrary

  setup %{conn: conn} do
    MusicFixtures.library!()

    %{"app_password" => key} =
      conn
      |> through_proxy("ada@example.test")
      |> post("/devices", %{"label" => "phone"})
      |> json_response(201)

    %{conn: via_proxy(conn), key: key}
  end

  test "spec-07 §6.3 the status is what is held, and whether a pass is under way", context do
    assert status(context, "getScanStatus") ==
             %{"scanning" => false, "count" => 3, "folderCount" => 2}
  end

  test "spec-07 §6.3 asking for a scan queues one pass, however often it is asked for", context do
    assert status(context, "startScan")["scanning"] == true
    assert status(context, "startScan")["scanning"] == true
    assert status(context, "getScanStatus")["scanning"] == true

    assert JobsRepo.aggregate(passes(), :count) == 1
  end

  test "spec-07 §6.3 a finished pass is when the library was last scanned", context do
    status(context, "startScan")

    JobsRepo.update_all(passes(),
      set: [state: "completed", completed_at: ~U[2026-09-01 10:00:00.000000Z]]
    )

    assert %{"scanning" => false, "lastScan" => "2026-09-01T10:00:00Z"} =
             status(context, "getScanStatus")
  end

  defp passes, do: from(j in Oban.Job, where: j.worker == ^inspect(AdoptFromLibrary))

  defp status(context, endpoint) do
    body =
      context.conn
      |> get("/rest/#{endpoint}", %{"apiKey" => context.key, "f" => "json"})
      |> json_response(200)
      |> Map.fetch!("subsonic-response")

    assert body["status"] == "ok", inspect(body["error"])
    body["scanStatus"]
  end
end
