defmodule Pluteus.Analysis.SidecarFailureTest do
  @moduledoc "What the analysing sidecar's failures are taken as, from a stand-in serving them."

  use ExUnit.Case, async: false

  alias Pluteus.Analysis.Sidecar
  alias Pluteus.Ingest.FindingWords

  defmodule Server do
    @moduledoc false
    import Plug.Conn

    def init(served), do: served

    def call(conn, {status, content_type, body}) do
      conn
      |> put_resp_content_type(content_type)
      |> send_resp(status, body)
    end
  end

  @request %{
    path: "/app/storage/a.flac",
    tools: ["pluteus-sidecar"],
    stream_index: nil,
    start_ms: nil,
    end_ms: nil
  }

  defp serving(status, content_type, body) do
    {:ok, server} =
      Bandit.start_link(
        plug: {Server, {status, content_type, body}},
        ip: {127, 0, 0, 1},
        port: 0,
        startup_log: false
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    configured = Application.fetch_env!(:pluteus, Sidecar)
    on_exit(fn -> Application.put_env(:pluteus, Sidecar, configured) end)

    Application.put_env(
      :pluteus,
      Sidecar,
      Keyword.put(configured, :url, "http://127.0.0.1:#{port}")
    )
  end

  test "an error answered in plain text is a transient failure in the sidecar's own words" do
    serving(500, "text/plain", "Internal Server Error")

    assert {:error, :transient, {500, "Internal Server Error"}} = Sidecar.analyse(@request)

    assert FindingWords.cause({500, "Internal Server Error"}) == %{
             "http_status" => 500,
             "output" => "Internal Server Error"
           }
  end

  test "a refusal answered in JSON is a permanent failure carrying its status" do
    serving(
      422,
      "application/json",
      ~s({"detail":{"undecodable":"no samples decoded"}})
    )

    assert {:error, :permanent, {422, %{"detail" => %{"undecodable" => "no samples decoded"}}}} =
             Sidecar.analyse(@request)
  end
end
