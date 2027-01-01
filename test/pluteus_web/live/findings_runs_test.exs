defmodule PluteusWeb.FindingsRunsTest do
  @moduledoc "How far adding the files a person named has come, as the findings pages show it."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.FindingFixtures

  alias Pluteus.Actor
  alias Pluteus.Ingest
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Ingest.SayKind.Run
  alias Pluteus.Library
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage.Mount

  setup %{conn: conn} do
    _system = Principals.system!()
    {:ok, member} = Principals.create_principal(%{role: "member"})
    books_mounted!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, member: member.id}
  end

  for page <- ["/findings", "/findings/kinds/category_undecided"] do
    test "spec-04 §6.3 #{page} shows a run under way and hears how it ended",
         %{conn: conn, member: member} do
      {run, findings} = started!(3, member)
      {:ok, live, _html} = opened(conn, unquote(page))

      assert has_element?(live, "#run-#{run.id}", "Photographs")
      assert has_element?(live, "#run-#{run.id}", "0 of 3")
      assert has_element?(live, "#run-#{run.id}-added", "0 photographs added")
      refute has_element?(live, "#run-#{run.id}-refused")

      ended!(findings, member)
      reread!(live)

      assert has_element?(live, "#run-#{run.id}", "Finished")
      assert has_element?(live, "#run-#{run.id}-refused", ~r/3 refused\s+· Already decided/)
      refute has_element?(live, "#run-#{run.id}-stop")
      assert has_element?(live, "#shell-announcement", "0 photographs added · 3 refused")
    end
  end

  test "spec-04 §6.3 what was refused is listed with its folder and why, a page at a time",
       %{conn: conn, member: member} do
    {run, findings} = started!(22, member)
    ended!(findings, member)
    {:ok, live, _html} = opened(conn, "/findings")
    files = "#run-#{run.id}-files"

    assert has_element?(live, "#{files}[hidden]")
    live |> element("#run-#{run.id}-show", "Show 22") |> render_click()

    refute has_element?(live, "#{files}[hidden]")
    assert has_element?(live, files, "books/Loose")
    assert has_element?(live, files, "Already decided")
    assert has_element?(live, "#{files}-shown", "20 of 22")
    assert listed(live, files) == 20

    live |> element("#{files}-more") |> render_click()
    assert listed(live, files) == 22
    refute has_element?(live, "#{files}-more")

    live |> element("#run-#{run.id}-show", "Close") |> render_click()
    assert has_element?(live, "#{files}[hidden]")
  end

  test "a refused file that opens nothing is not lit as a link", %{conn: conn, member: member} do
    {run, findings} = started!(1, member)
    ended!(findings, member)
    for finding <- findings, do: Repo.delete!(finding)
    {:ok, live, _html} = opened(conn, "/findings")
    live |> element("#run-#{run.id}-show") |> render_click()

    assert has_element?(live, "#run-#{run.id}-files li")
    refute has_element?(live, "#run-#{run.id}-files li a")
    refute has_element?(live, ~s|#run-#{run.id}-files li[class*="hover:"]|)
  end

  test "spec-04 §6.3 Stop leaves what was not reached undecided", %{conn: conn, member: member} do
    {run, _findings} = started!(3, member)
    {:ok, live, _html} = opened(conn, "/findings")

    stopping = live |> element("#run-#{run.id}-stop", "Stop") |> render_click()

    assert stopping
           |> LazyHTML.from_document()
           |> LazyHTML.query("#shell-announcement")
           |> LazyHTML.text() =~ "Stopping"

    done!()
    reread!(live)

    assert has_element?(live, "#run-#{run.id}", "Stopped")
    assert has_element?(live, "#run-#{run.id}-left", "3 files left undecided")
    assert [_, _, _] = Ingest.open_findings()
  end

  test "a run that ended more than a day ago is not shown", %{conn: conn, member: member} do
    {run, findings} = started!(1, member)
    ended!(findings, member)

    Repo.get!(Run, run.id)
    |> Ecto.Changeset.change(finished_at: DateTime.add(DateTime.utc_now(), -25, :hour))
    |> Repo.update!()

    {:ok, live, _html} = opened(conn, "/findings")

    refute has_element?(live, "#run-#{run.id}")
  end

  defp books_mounted! do
    configured = Application.fetch_env!(:pluteus, Library)
    path = Path.join(System.tmp_dir!(), "pluteus-books-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    on_exit(fn ->
      Application.put_env(:pluteus, Library, configured)
      File.rm_rf!(path)
    end)

    root = %{name: "books", path: path, verification_interval_seconds: 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [root]))
  end

  defp started!(count, member) do
    findings = for number <- 1..count, do: picture!("books", "Loose/#{number}.jpg")
    {:ok, run} = SayKind.start(member, "photograph", Enum.map(findings, & &1.id))
    {run, findings}
  end

  defp ended!(findings, member) do
    for finding <- findings, do: {:ok, _} = Ingest.clear_finding(finding.id, member)
    done!()
  end

  defp done!(rounds \\ 20)
  defp done!(0), do: flunk("the files were still waiting after every round")
  defp done!(rounds), do: if(SayKind.round() != :done, do: done!(rounds - 1))

  defp opened(conn, at) do
    :ok = Actor.set("")
    live(conn, at)
  end

  defp reread!(live) do
    case :sys.get_state(live.pid).socket.assigns.reread do
      {:idle, _read_at} -> :ok
      :due -> reread!(live)
    end
  end

  defp listed(live, files) do
    live
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#{files} li")
    |> Enum.count()
  end
end
