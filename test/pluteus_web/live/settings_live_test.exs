defmodule PluteusWeb.SettingsLiveTest do
  @moduledoc "The settings page: what the deployment is configured with and doing, for an Administrator."

  use PluteusWeb.ConnCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Assets
  alias Pluteus.Ingest.Place
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageServices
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

  describe "storage services" do
    defp beside(name \\ "nas", roots \\ ["library"]) do
      key = a_key()
      {:ok, service} = StorageServices.join(key, %{said(roots) | name: name})
      {key, service}
    end

    test "spec-11 §7 one that waits is shown with its code, and is approved from the page",
         %{conn: conn} do
      {_key, service} = beside()
      {:ok, live, _html} = live(conn, ~p"/settings")
      card = "#storage-service-#{service.id}"

      assert has_element?(live, card, service.code)
      assert has_element?(live, "#{card}-standing", "Waiting for approval")

      live |> element("#{card}-approve") |> render_click()

      assert has_element?(live, "#{card}-standing", "Connected")
      refute has_element?(live, "#{card}-approve")
      assert StorageServices.standing(Repo.reload!(service)) == :approved
    end

    test "one that asks while the page is open appears on it", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")
      assert has_element?(live, "#settings-storage-services-none", "None connected")

      {_key, service} = beside()
      _relayed = render(live)

      assert has_element?(live, "#storage-service-#{service.id}-standing", "Waiting for approval")
    end

    test "one refused leaves the page, and is shown again while it still asks", %{conn: conn} do
      {key, service} = beside()
      {:ok, live, _html} = live(conn, ~p"/settings")
      card = "#storage-service-#{service.id}"

      live |> element("#{card}-refuse") |> render_click()
      refute has_element?(live, card)

      assert {:error, :revoked} = StorageServices.admit(key)
      {:ok, live, _html} = live(conn, ~p"/settings")
      assert has_element?(live, "#{card}-standing", "Revoked · still asking")
      refute has_element?(live, "#{card}-approve")
    end

    test "an approved one is revoked from the page", %{conn: conn} do
      service = an_approved_service!(["library", "photos"])
      {:ok, live, _html} = live(conn, ~p"/settings")
      card = "#storage-service-#{service.id}"

      assert has_element?(live, card, "library, photos (not a root)")
      live |> element("#{card}-revoke") |> render_click()

      refute has_element?(live, card)
      assert StorageServices.standing(Repo.reload!(service)) == :revoked
    end

    test "one not heard from says when it was last seen", %{conn: conn} do
      service = an_approved_service!(["library"])

      service
      |> Ecto.Changeset.change(last_seen_at: ~U[2026-12-01 03:04:00.000000Z])
      |> Repo.update!()

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(
               live,
               "#storage-service-#{service.id}-standing",
               "Last seen 1 December 2026, 03:04"
             )
    end

    test "spec-11 §7 a file neither read nor sent is listed once, with why it last was not",
         %{conn: conn, configured: configured} do
      music = a_root!("music", true)
      Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [music]))
      File.write!(Path.join(music.path, "01.flac"), media!(:flac, tags: %{"album" => "An Album"}))

      now = DateTime.utc_now()
      Adopt.pass(now: now, settle_seconds: 60)
      Adopt.pass(now: DateTime.add(now, 60), settle_seconds: 60)
      assert [{id, :placed}] = Place.place_due(inbox!())

      :ok = StorageServices.ask(id)
      :ok = StorageServices.want_only([id])
      service = an_approved_service!(["music"])

      assert unread_after(conn, service, id, :missing) =~ "Missing"

      said = "No wav codec tag found for codec pcm_dvd"
      shown = unread_after(conn, service, id, {:unsendable, said})
      assert shown =~ "Sound · Not copied · #{said}"
      refute shown =~ "Missing"
    end

    defp unread_after(conn, service, id, outcome) do
      {:ok, [work]} = StorageServices.claim(service, service.roots)
      :recorded = StorageServices.report(service, work.lease, outcome)

      {:ok, live, _html} = live(conn, ~p"/settings")
      assert has_element?(live, "#settings-unread h3", ~r/Not read or copied\s+1$/)
      live |> element("#settings-unread-#{id}") |> render()
    end

    test "a decision on a request already forgotten is said, not raised", %{conn: conn} do
      {_key, service} = beside()
      {:ok, live, _html} = live(conn, ~p"/settings")
      Repo.delete!(service)

      live |> element("#storage-service-#{service.id}-approve") |> render_click()

      assert has_element?(live, "#flash-error", "Request expired")
    end
  end
end
