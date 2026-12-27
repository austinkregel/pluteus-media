defmodule PluteusWeb.SettingsLiveTest do
  @moduledoc "The settings page: what the deployment is configured with and doing, for an Administrator."

  use PluteusWeb.ConnCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  alias Pluteus.Assets
  alias Pluteus.Library
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount
  alias Pluteus.Workers.AdoptFromLibrary
  alias PluteusWeb.Passes

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    subject = a_subject()
    {:ok, admin} = Principals.create_principal(%{role: "administrator", username: "ada"})
    {:ok, _bound} = Principals.bind_identity(admin.id, issuer(), subject)

    %{conn: build_conn() |> signed_in_as(subject) |> on_a_surface(), configured: configured}
  end

  defp a_root!(name, mounted?) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)

    if mounted? do
      sentinel = Path.join(path, Mount.sentinel())
      File.mkdir_p!(Path.dirname(sentinel))
      File.write!(sentinel, "")
    end

    %{name: name, path: path, verification_interval_seconds: 90 * 86_400}
  end

  test "an Administrator sees each root with its path and whether it is mounted",
       %{conn: conn, configured: configured} do
    music = a_root!("music", true)
    shows = a_root!("shows", false)

    Application.put_env(
      :pluteus,
      Library,
      Keyword.put(configured, :roots, [music, shows])
    )

    {:ok, live, _html} = live(conn, ~p"/settings")

    assert has_element?(live, "#settings-root-music", music.path)
    assert has_element?(live, "#settings-root-music-mounted", "Mounted")
    assert has_element?(live, "#settings-root-music", "Not fingerprinted")
    assert has_element?(live, "#settings-root-shows-mounted", "Not mounted")
  end

  test "each root says how often its files are checked for corruption, or that they are not",
       %{conn: conn, configured: configured} do
    Application.put_env(
      :pluteus,
      Library,
      Keyword.put(configured, :roots, [a_root!("music", true)])
    )

    checks = Application.fetch_env!(:pluteus, Assets)
    on_exit(fn -> Application.put_env(:pluteus, Assets, checks) end)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert live |> element("#settings-root-music") |> render() =~ ~r/Corruption checks.*Off/s

    Application.put_env(:pluteus, Assets, library_corruption_checks: true)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert has_element?(live, "#settings-root-music", "Every 90 days")
  end

  test "the hours in which whole files are read are given with their offset from UTC",
       %{conn: conn} do
    hours = Application.fetch_env!(:pluteus, ReadingHours)
    on_exit(fn -> Application.put_env(:pluteus, ReadingHours, hours) end)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert has_element?(live, "#settings-reading-hours", "all day")

    Application.put_env(
      :pluteus,
      ReadingHours,
      Keyword.merge(hours, from: ~T[01:00:00], until: ~T[05:00:00])
    )

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert has_element?(live, "#settings-reading-hours", "01:00–05:00 · UTC")
  end

  test "with no roots configured, the page says so", %{conn: conn, configured: configured} do
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, []))

    {:ok, live, _html} = live(conn, ~p"/settings")

    assert has_element?(live, "#settings-roots-none", "None configured")
  end

  test "every scheduled pass is listed with when it runs next and when it last finished",
       %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings")

    for pass <- Operations.passes() do
      row = "#settings-pass-" <> slug(pass.key)
      assert has_element?(live, row, Passes.said(pass.worker, pass.args))
      assert has_element?(live, row, "Never")
    end
  end

  test "Run now queues the pass once, and a second press finds it already queued",
       %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings")

    button = "#roots-run-pluteus-workers-adoptfromlibrary"

    assert live |> element(button) |> render_click() =~ "Queued"
    assert_enqueued(worker: Pluteus.Workers.AdoptFromLibrary)

    assert live |> element(button) |> render_click() =~ "Already queued"
    assert [_one] = all_enqueued(worker: Pluteus.Workers.AdoptFromLibrary)
  end

  test "a job queued elsewhere reaches the open page without a reload", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/settings")
    row = "#settings-pass-pluteus-workers-adoptfromlibrary"

    assert has_element?(live, row, "Idle")

    {:ok, _job} = Oban.insert(AdoptFromLibrary.new(%{}))
    _relayed = render(live)

    assert has_element?(live, row, "1 waiting")
  end

  test "the identity menu offers Settings to an Administrator", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/everything")

    assert has_element?(live, "#rail-settings", "Settings")
  end

  test "a Member is refused the page and is not offered it" do
    subject = a_subject("bo")
    conn = build_conn() |> signed_in_as(subject) |> on_a_surface()

    assert conn |> get(~p"/settings") |> response(403)

    {:ok, live, _html} = live(conn, ~p"/everything")
    refute has_element?(live, "#rail-settings")
  end

  test "every worker the deployment schedules or queues has a name on the page" do
    workers =
      for path <- Path.wildcard("lib/pluteus/workers/*.ex"),
          source = File.read!(path),
          source =~ "use Oban.Worker",
          [_, module] <- [Regex.run(~r/defmodule (\S+) do/, source)],
          do: module

    for worker <- workers, worker != "Pluteus.Workers.AcquireCorpus" do
      assert worker in Passes.named(), "#{worker} has no name on the settings page"
    end

    for pass <- Operations.passes(), do: assert(is_binary(Passes.said(pass.worker, pass.args)))
  end

  defp slug(key), do: key |> String.replace(~r/[^A-Za-z0-9]+/, "-") |> String.downcase()
end
