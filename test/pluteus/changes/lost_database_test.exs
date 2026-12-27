defmodule Pluteus.Changes.LostDatabaseTest do
  @moduledoc "The change feed's processes while the catalogue drops their connections."

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Ecto.Adapters.SQL.Sandbox
  alias Pluteus.Changes
  alias Pluteus.Changes.Consumption
  alias Pluteus.Changes.Release
  alias Pluteus.Repo

  @interval 20
  @patience 10_000

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)

    options =
      Repo.config()
      |> Keyword.drop([:pool, :pool_size])
      |> Keyword.merge(pool_size: 1, parameters: [application_name: "observer"])

    %{observer: start_supervised!({Postgrex, options})}
  end

  test "the consumption listener keeps its process and hears the next change", %{
    observer: observer
  } do
    listening = Process.whereis(Consumption)
    principal_id = Ecto.UUID.generate()
    :ok = Changes.subscribe_consumption(principal_id)

    capture_log(fn ->
      drop_connections(observer)

      eventually(fn ->
        Postgrex.query!(observer, "SELECT pg_notify('consumption', $1)", [
          principal_id <> " stars"
        ])

        assert_receive {:consumption_changed, "stars"}, 100
      end)
    end)

    assert Process.whereis(Consumption) == listening
  end

  test "the released number survives, the loss is logged, and the feed advances again", %{
    observer: observer
  } do
    release = start_supervised!({Release, interval: @interval})
    before = allocate(observer)
    eventually(fn -> assert Release.released() >= before end)

    log =
      capture_log(fn ->
        drop_connections(observer)
        later = allocate(observer)
        eventually(fn -> assert Release.released() >= later end)
      end)

    assert log =~ "The change feed stays at "
    assert Process.whereis(Release) == release
  end

  defp drop_connections(observer) do
    held = connections(observer)
    assert held > 1

    Postgrex.query!(
      observer,
      """
      SELECT pg_terminate_backend(pid) FROM pg_stat_activity
      WHERE datname = current_database() AND application_name <> 'observer'
        AND backend_type = 'client backend'
      """,
      []
    )

    eventually(fn -> assert connections(observer) >= held end)
  end

  defp connections(observer) do
    [[count]] =
      Postgrex.query!(
        observer,
        """
        SELECT count(*) FROM pg_stat_activity
        WHERE datname = current_database() AND application_name <> 'observer'
          AND backend_type = 'client backend'
        """,
        []
      ).rows

    count
  end

  defp allocate(observer) do
    [[number]] = Postgrex.query!(observer, "SELECT nextval('catalog_writes_id_seq')", []).rows
    number
  end

  defp eventually(check, deadline \\ System.monotonic_time(:millisecond) + @patience) do
    check.()
  rescue
    error in ExUnit.AssertionError ->
      if System.monotonic_time(:millisecond) > deadline, do: reraise(error, __STACKTRACE__)
      Process.sleep(@interval)
      eventually(check, deadline)
  end
end
