defmodule PluteusWeb.SettingsLiveTest do
  @moduledoc "The settings page: what the deployment is configured with and doing, for an Administrator."

  use PluteusWeb.ConnCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.JobFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Annotations
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Jobs
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageFixtures
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Reading
  alias Pluteus.Workers.AcquireCorpus
  alias Pluteus.Workers.AdoptFromLibrary
  alias Pluteus.Workers.AdoptSighted
  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.FetchCorpusFile
  alias Pluteus.Workers.GeneratePresentationAsset
  alias Pluteus.Workers.ImportCorpus
  alias Pluteus.Workers.ResolveCredits
  alias Pluteus.Workers.VerifyAsset
  alias PluteusWeb.Clock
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
    refute has_element?(live, "#settings-root-music-away")
    assert has_element?(live, "#settings-root-shows-away", "Not mounted")
    assert has_element?(live, "#settings-root-shows", "no .pluteus/mount-check")
    assert has_element?(live, "#settings-mounts", "1 root not mounted")
  end

  test "each root and the inbox has its files by stage, and the stages their totals",
       %{conn: conn, configured: configured} do
    roots = [a_root!("music", true), a_root!("shows", true)]
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, roots))

    for {root, digest} <- [{"music", "a"}, {"music", nil}, {"music", nil}, {"shows", nil}],
        do: a_library_file!(root, digest)

    {:ok, live, _html} = live(conn, ~p"/settings")

    assert figures(live, "#settings-root-music") == ["3", "0", "0", "0", "33%"]
    assert figures(live, "#settings-root-shows") == ["1", "0", "0", "0", "0%"]
    assert figures(live, "#settings-inbox") == ["0", "0", "0", "–", "–"]

    assert text(live, "#settings-to-read") =~ "4 3 in music"
    assert text(live, "#settings-fingerprinted") =~ "1 25%"
    assert has_element?(live, "#settings-library-said", "4 files")
    assert has_element?(live, "#settings-mounts", "2 of 2 roots mounted")
  end

  defp a_library_file!(root, digest) do
    id = Ecto.UUID.generate()

    Repo.insert!(%Acquisition{
      id: id,
      root: root,
      inbox_path: "#{id}.flac",
      inbox_directory: "",
      location: "library:#{root}/#{id}.flac",
      state: :stored,
      size: 1,
      mtime: 1,
      sample: "sample",
      digest: digest,
      digest_algorithm: digest && "sha256"
    })
  end

  defp text(live, selector) do
    live
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp figures(live, row) do
    for cell <- live |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#{row} > td"),
        do: cell |> LazyHTML.text() |> String.trim()
  end

  test "how often files are checked for corruption is given once, and by root where they differ",
       %{conn: conn, configured: configured} do
    music = a_root!("music", true)
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [music]))

    checks = Application.fetch_env!(:pluteus, Assets)
    on_exit(fn -> Application.put_env(:pluteus, Assets, checks) end)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert text(live, "#settings-corruption-checks") == "Off"

    Application.put_env(:pluteus, Assets, library_corruption_checks: true)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert text(live, "#settings-corruption-checks") == "Every 90 days"

    shows = %{a_root!("shows", true) | verification_interval_seconds: 30 * 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [music, shows]))

    {:ok, live, _html} = live(conn, ~p"/settings")

    assert text(live, "#settings-corruption-checks") ==
             "music every 90 days · shows every 30 days"
  end

  test "the hours in which whole files are read are given, and the deployment's offset from UTC",
       %{conn: conn} do
    hours = Application.fetch_env!(:pluteus, ReadingHours)
    on_exit(fn -> Application.put_env(:pluteus, ReadingHours, hours) end)

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert has_element?(live, "#settings-reading-hours", "All day")

    Application.put_env(
      :pluteus,
      ReadingHours,
      Keyword.merge(hours, from: ~T[01:00:00], until: ~T[05:00:00])
    )

    {:ok, live, _html} = live(conn, ~p"/settings")
    assert has_element?(live, "#settings-reading-hours", "01:00–05:00")
    assert has_element?(live, "#settings-time-zone", "UTC")
  end

  test "with no roots configured, the page says so and still counts the inbox",
       %{conn: conn, configured: configured} do
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, []))

    {:ok, live, _html} = live(conn, ~p"/settings")

    assert has_element?(live, "#settings-roots-none", "No library roots")
    refute has_element?(live, "#settings-mounts")
    assert has_element?(live, "#settings-inbox")
  end

  describe "passes" do
    test "each is listed with a way to its page and to run it, and what it last did",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")

      for pass <- Operations.passes() do
        name = Passes.said(pass.worker, pass.args)
        slug = Passes.slug(name)

        assert has_element?(live, "#settings-job-#{slug}-link[href='/settings/jobs/#{slug}']")
        assert has_element?(live, "#settings-job-#{slug}", "None this week")
        assert has_element?(live, "#run-#{slug}[aria-label='Run #{name} now']")
        assert has_element?(live, "#settings-job-#{slug}-link-narrow")
        assert has_element?(live, "#run-#{slug}-narrow")
      end
    end

    test "running one queues it once, and a second press finds it already queued",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")

      live |> element("#library-run-library-roots") |> render_click()
      assert has_element?(live, "#flash-info", "Library roots queued")
      assert_enqueued(worker: AdoptFromLibrary)

      live |> element("#run-library-roots") |> render_click()
      assert has_element?(live, "#flash-info", "Library roots already queued")
      assert [_one] = all_enqueued(worker: AdoptFromLibrary)
    end

    test "one queued elsewhere reaches the open page without a reload", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")
      row = "#settings-job-library-roots"

      refute has_element?(live, row, "1 waiting")

      {:ok, _job} = Oban.insert(AdoptFromLibrary.new(%{}))
      _relayed = render(live)

      assert has_element?(live, row, "1 waiting")
    end

    test "its latest runs are said in words, as their marks show them", %{conn: conn} do
      finished!(ResolveCredits, ago(20))
      failed!(ResolveCredits, ago(10), "Interrupted", state: "cancelled")
      finished!(AdoptFromLibrary, ago(10))

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(
               live,
               "#settings-job-credits [role=img][aria-label='Latest 2 · 1 failed · 1 finished']"
             )

      assert has_element?(
               live,
               "#settings-job-library-roots [role=img][aria-label='Latest 1 finished']"
             )
    end

    test "queued work with no pass of its own is listed only while there is some",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")
      refute has_element?(live, "#settings-job-new-library-files")

      unfinished!(AdoptSighted, "executing")

      {:ok, live, _html} = live(conn, ~p"/settings")
      assert has_element?(live, "#settings-job-new-library-files", "As needed")
      assert has_element?(live, "#settings-job-new-library-files", "Running")
    end
  end

  describe "failures" do
    test "with none, the page has no list of them", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(live, "#settings-health", "Nothing failing")
      refute has_element?(live, "#settings-failures")
    end

    test "a failing pass leads them, with its cause, and links to its page", %{conn: conn} do
      failed!(
        ResolveCredits,
        ago(30),
        returned(ResolveCredits, {:cancel, :no_musicbrainz_contact_configured}),
        state: "cancelled"
      )

      failed!(AnalyseInput, ago(10), unreachable(AnalyseInput, ~c"sidecar", 8000))

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(live, "#settings-health", "1 pass failing")

      assert text(live, "#settings-failure-credits") =~
               "Credits Failing No MusicBrainz contact · MUSICBRAINZ_CONTACT not set"

      assert text(live, "#settings-failure-analysis") =~
               "Analysis 1 this week sidecar:8000 unreachable · Connection refused"

      assert text(live, "#settings-failures") =~ ~r/Credits.*Analysis/

      assert {:ok, _job, _html} =
               live
               |> element("#settings-failure-credits")
               |> render_click()
               |> follow_redirect(conn, ~p"/settings/jobs/credits")
    end

    test "a pass that has finished since is not among them", %{conn: conn} do
      failed!(ResolveCredits, ago(30), "Interrupted", state: "discarded")
      finished!(ResolveCredits, ago(10))

      {:ok, live, _html} = live(conn, ~p"/settings")

      refute has_element?(live, "#settings-failures")
    end

    test "work that failed while no pass is failing is counted for the week", %{conn: conn} do
      for minutes <- [10, 20], do: failed!(AnalyseInput, ago(minutes), "Interrupted")

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(live, "#settings-health", "2 failed this week")
    end

    test "work that failed with no error recorded is among them, and says so", %{conn: conn} do
      failed_unsaid!(ImportCorpus, ago(10), args: %{"corpus" => "open_library"})

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(live, "#settings-health", "1 failed this week")

      assert text(live, "#settings-failure-reference-data-import") =~
               "Reference data import 1 this week No error recorded"
    end

    test "a pass whose latest run failed with no error recorded is failing", %{conn: conn} do
      finished!(AdoptFromLibrary, ago(20))
      failed_unsaid!(AdoptFromLibrary, ago(10))

      {:ok, live, _html} = live(conn, ~p"/settings")

      assert has_element?(live, "#settings-health", "1 pass failing")

      assert text(live, "#settings-failure-library-roots") =~
               "Library roots Failing No error recorded"

      assert has_element?(
               live,
               "#settings-job-library-roots [role=img][aria-label='Latest 2 · 1 failed · 1 finished']"
             )
    end
  end

  describe "a job of every worker, whatever state it is in" do
    @errors [
      [],
      ["Interrupted"],
      ["Interrupted", "** (MatchError) no match of right hand side value:\n\n    %{}\n"]
    ]

    test "leaves every page standing, and each failure on it", %{conn: conn} do
      passes = for pass <- Operations.passes(), do: {pass.worker, pass.args}
      jobs = passes ++ queued()

      pages =
        for {worker, args} <-
              [{ResolveCredits, %{}}, {AcquireCorpus, %{"corpus" => "imdb"}}] ++ queued(),
            do: Passes.said(worker, args)

      for state <- job_states(), errors <- @errors do
        for {worker, args} <- jobs, do: in_state!(worker, state, ago(5), errors, args: args)

        {:ok, live, _html} = live(conn, ~p"/settings")

        if state == "discarded" do
          for {worker, args} <- jobs do
            failure = "#settings-failure-#{worker |> Passes.said(args) |> Passes.slug()}"
            assert text(live, failure) =~ cause(errors)
          end
        end

        for name <- pages do
          {:ok, page, _html} = live(conn, ~p"/settings/jobs/#{Passes.slug(name)}")
          assert has_element?(page, "#settings-job-title", name)
        end

        Jobs.Repo.delete_all(Oban.Job)
      end
    end

    test "is one this test makes" do
      made = for {worker, _args} <- queued(), do: inspect(worker)

      assert Enum.sort(made) ==
               Passes.named() |> Enum.reject(&Operations.scheduled?/1) |> Enum.sort()
    end

    defp queued do
      [
        {AdoptSighted, %{}},
        {AnalyseInput, %{"input_id" => Ecto.UUID.generate()}},
        {VerifyAsset, %{"asset_id" => Ecto.UUID.generate()}},
        {GeneratePresentationAsset,
         %{"subject_id" => Ecto.UUID.generate(), "profile" => "thumbnail", "ordinal" => 0}},
        {FetchCorpusFile, %{"corpus" => "imdb", "snapshot_id" => 1, "file" => "names.tsv.gz"}},
        {ImportCorpus, %{"corpus" => "open_library", "snapshot_id" => 1}}
      ]
    end

    defp job_states do
      %{rows: rows} = Jobs.Repo.query!("SELECT unnest(enum_range(NULL::oban_job_state))::text")
      List.flatten(rows)
    end

    defp cause([]), do: "No error recorded"
    defp cause(["Interrupted"]), do: "Interrupted"
    defp cause([_earlier, _match_error]), do: "no match of right hand side value: · MatchError"
  end

  describe "everything the page has words for" do
    test "a finding of each stage is counted", %{conn: conn} do
      for stage <- Ecto.Enum.values(Finding, :stage), do: a_finding!(stage)

      {:ok, live, _html} = live(conn, ~p"/settings")

      for stage <- Ecto.Enum.values(Finding, :stage) do
        assert text(live, "#settings-findings-#{stage}") =~ ~r/\A[[:alpha:] -]+1\z/
      end
    end

    defp a_finding!(stage) do
      %{stage: stage, kind: "transient_failure_exhausted", permanent: false, detail: %{}}
      |> Map.merge(about(stage))
      |> Ingest.record_finding()
    end

    defp about(:analyse) do
      {:ok, %{manifestation: recording}} = Catalog.create_work("Dolphin Dance")
      {:ok, tool} = Annotations.record_tool_version("measures", "1")
      %{input_id: recording.id, tool_version_id: tool.id}
    end

    defp about(stage), do: %{location: "#{stage}"}

    test "a newest snapshot in each state, and each refusal, is said beside its corpus",
         %{conn: conn} do
      row = "#settings-job-reference-data-imdb"
      refused = ~w(size_disagrees digest_disagrees schema_sequence_differs)

      held =
        for(state <- Ecto.Enum.values(Snapshot, :state) -- [:refused], do: {state, nil}) ++
          for(why <- refused, do: {:refused, why})

      for {state, why} <- held do
        Corpus.Repo.delete_all(Snapshot)

        Corpus.Repo.insert!(%Snapshot{
          corpus: "imdb",
          stated_on: Date.utc_today(),
          state: state,
          refused_because: why,
          imported_at: if(state == :imported, do: DateTime.utc_now())
        })

        {:ok, live, _html} = live(conn, ~p"/settings")
        assert has_element?(live, row, said_of(state))
      end
    end

    defp said_of(:fetching), do: "Fetching"
    defp said_of(:verified), do: "Importing"
    defp said_of(:refused), do: "Refused"
    defp said_of(:imported), do: Clock.day(Date.utc_today(), Date.utc_today())

    test "a file in the inbox held back for each reason says which", %{conn: conn} do
      inbox = inbox!()
      File.ln_s!("/nowhere", Path.join(inbox, "linked.flac"))
      File.write!(Path.join(inbox, ".DS_Store"), "")
      {"", 0} = System.cmd("mkfifo", [Path.join(inbox, "pipe.flac")])

      {:ok, live, _html} = live(conn, ~p"/settings")
      held = text(live, "#settings-held-back")

      assert held =~ ~r/linked\.flac ?· Symbolic link/
      assert held =~ ~r/\.DS_Store ?· Ignored/
      assert held =~ ~r/pipe\.flac ?· Not a regular file/
    end

    test "a library file not read or copied says why, for each way that ends",
         %{conn: conn, configured: configured} do
      id = a_placed_song!(configured)

      for outcome <- Ecto.Enum.values(Reading, :outcome) do
        Repo.delete_all(Reading)

        Repo.insert!(%Reading{
          asset_id: id,
          kind: :digest,
          outcome: outcome,
          error: if(outcome in [:unreadable, :unsendable], do: "EIO"),
          finished_at: DateTime.utc_now()
        })

        {:ok, live, _html} = live(conn, ~p"/settings")
        assert text(live, "#settings-unread-#{id}") =~ unread_words(outcome)
      end
    end

    defp unread_words(:changed), do: "Changed since adoption"
    defp unread_words(:missing), do: "Missing"
    defp unread_words(:unreadable), do: "Unreadable · EIO"
    defp unread_words(:another_file), do: "Another file"
    defp unread_words(:unsendable), do: "Sound · Not copied · EIO"
    defp unread_words(:another_sound), do: "Sound · Doesn't match the file"
  end

  describe "a job's page" do
    test "work that failed with no error recorded says so, with nothing to copy", %{conn: conn} do
      failed_unsaid!(AnalyseInput, ago(20),
        args: %{"input_id" => Ecto.UUID.generate()},
        attempt: 4
      )

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/analysis")

      assert has_element?(live, "#settings-job-failed", "1 failed this week")
      assert has_element?(live, "#settings-job-errors-0", "Not recorded")
      refute has_element?(live, "#settings-job-errors-0 [dir=ltr]")

      assert text(live, "#settings-job-latest-said") =~
               ~r/\ANo error recorded · .* attempt 4 of 4/

      refute has_element?(live, "#settings-job-latest-text")
      refute has_element?(live, "#settings-job-latest-copy")
      assert has_element?(live, "#settings-job-files td", "Not recorded")
    end

    test "a pass that failed with no error recorded says so, and keeps the run", %{conn: conn} do
      finished!(AdoptFromLibrary, ago(20))
      failed_unsaid!(AdoptFromLibrary, ago(10))

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/library-roots")

      assert has_element?(live, "#settings-job-facts", "Failing")
      assert has_element?(live, "#settings-job-finished", "1 of the latest 2 finished")
      assert has_element?(live, "#settings-job-error-heading", "No error recorded")
      assert has_element?(live, "#settings-job-error", "Pluteus.Workers.AdoptFromLibrary")
      refute has_element?(live, "#settings-job-error-text")
      refute has_element?(live, "#settings-job-error-copy")
      assert has_element?(live, "#settings-job-runs tbody td", "Not recorded")
    end

    test "a failing pass gives its error whole, where it runs, and its runs", %{conn: conn} do
      finished!(ResolveCredits, ago(30))
      error = returned(ResolveCredits, {:cancel, :no_musicbrainz_contact_configured})

      for minutes <- [20, 10],
          do: failed!(ResolveCredits, ago(minutes), error, state: "cancelled")

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/credits")

      assert has_element?(live, "#settings-job-title", "Credits")
      assert has_element?(live, "#settings-job-facts", "Failing")
      assert has_element?(live, "#settings-job-finished", "1 of the latest 3 finished")
      assert has_element?(live, "#settings-job-error-heading", "No MusicBrainz contact")
      assert has_element?(live, "#settings-job-error-said", "Latest 2 runs")
      assert has_element?(live, "#settings-job-error-text", error)
      assert has_element?(live, "#settings-job-error", "Pluteus.Workers.ResolveCredits")
      assert has_element?(live, "#settings-job-runs tbody tr", "Failed")
      refute has_element?(live, "#settings-job-runs", "Cancelled")
      assert has_element?(live, "#settings-job-runs-list-shown", "3 of 3")
    end

    test "queued work's failures are by day, by cause and by file", %{conn: conn} do
      refused = unreachable(AnalyseInput, ~c"sidecar", 8000)
      gone = %{"input_id" => Ecto.UUID.generate()}

      for minutes <- [40, 30], do: failed!(AnalyseInput, ago(minutes), refused, args: gone)
      failed!(AnalyseInput, ago(20), "Interrupted", args: gone, attempt: 2)

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/analysis")

      assert has_element?(live, "#settings-job-failed", "3 failed this week")
      assert has_element?(live, "#settings-job-days-said", "3 this week")
      assert text(live, "#settings-job-errors-0") =~ "sidecar:8000 unreachable"
      assert figures(live, "#settings-job-errors-0") |> Enum.at(1) == "2"
      assert text(live, "#settings-job-errors-1") =~ "Interrupted"
      assert has_element?(live, "#settings-job-latest-said", "attempt 2 of 4")
      assert has_element?(live, "#settings-job-files", "No longer held")
      assert has_element?(live, "#settings-job-files-shown", "3 of 3")
    end

    test "a failed check links to the holding its file belongs to", %{conn: conn} do
      {:ok, %{work: work, manifestation: edition}} = Catalog.create_work("Letter from Ada")
      {:ok, %{digital_item: item}} = Catalog.create_digital_item(edition.id, "Letter")

      {:ok, %{asset: asset}} =
        Catalog.create_asset(
          item.id,
          %{
            location: StorageFixtures.stored!("letter.png", StorageFixtures.png("letter")),
            essence: :lossless,
            verification_interval_seconds: 90 * 86_400,
            roles: [%{role_class: :acquired, role: "original-scan"}]
          },
          "letter.png"
        )

      %{id: job} =
        failed!(VerifyAsset, ago(5), "Interrupted", args: %{"asset_id" => asset.id})

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/verification")

      assert has_element?(
               live,
               "#settings-job-failure-#{job}-holding[href='/works/#{work.id}']"
             )
    end

    test "more runs are shown when asked for, and a count that is none is refused",
         %{conn: conn} do
      for minutes <- 1..10, do: finished!(ResolveCredits, ago(minutes))

      {:ok, live, _html} = live(conn, ~p"/settings/jobs/credits")
      assert has_element?(live, "#settings-job-runs-list-shown", "8 of 10")

      live |> element("#settings-job-runs-list-more") |> render_click()
      assert has_element?(live, "#settings-job-runs-list-shown", "10 of 10")

      assert_raise Plug.BadRequestError, fn ->
        live(conn, ~p"/settings/jobs/credits?runs=none")
      end
    end

    test "the reading hours are given for checks, and not for analysis, which runs at any hour",
         %{conn: conn} do
      hours = Application.fetch_env!(:pluteus, ReadingHours)
      on_exit(fn -> Application.put_env(:pluteus, ReadingHours, hours) end)
      night = Keyword.merge(hours, from: ~T[01:00:00], until: ~T[05:00:00])
      Application.put_env(:pluteus, ReadingHours, night)

      {:ok, checks, _html} = live(conn, ~p"/settings/jobs/verification")
      assert has_element?(checks, "#settings-job-facts", "Checked 01:00–05:00")

      {:ok, analysis, _html} = live(conn, ~p"/settings/jobs/analysis")
      refute has_element?(analysis, "#settings-job-facts", "01:00–05:00")
    end

    test "every pass and every kind of queued work has one", %{conn: conn} do
      scheduled = for pass <- Operations.passes(), do: Passes.said(pass.worker, pass.args)
      queued = for worker <- Passes.named(), do: Passes.said(worker)

      for name <- Enum.uniq(scheduled ++ queued) do
        {:ok, live, _html} = live(conn, ~p"/settings/jobs/#{Passes.slug(name)}")
        assert has_element?(live, "#settings-job-title", name)
      end
    end

    test "it is run from there too", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/settings/jobs/library-roots")

      live |> element("#settings-job-run") |> render_click()

      assert has_element?(live, "#flash-info", "Library roots queued")
      assert has_element?(live, "#settings-job-activity", "1 waiting")
    end

    test "a name nothing has is not found", %{conn: conn} do
      assert_raise PluteusWeb.NotFoundError, fn -> live(conn, ~p"/settings/jobs/nothing") end
    end
  end

  defp ago(minutes), do: DateTime.add(DateTime.utc_now(), -minutes, :minute)

  test "the identity menu offers Settings to an Administrator", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/everything")

    assert has_element?(live, "#rail-settings", "Settings")
  end

  test "a Member is refused the page and is not offered it" do
    subject = a_subject("bo")
    conn = build_conn() |> signed_in_as(subject) |> on_a_surface()

    for path <- [~p"/settings", ~p"/settings/jobs/credits"],
        do: assert(conn |> get(path) |> response(403))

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

      seen = Clock.at(~U[2026-12-01 03:04:00Z], DateTime.utc_now())
      assert seen =~ "1 Dec"

      assert has_element?(
               live,
               "#storage-service-#{service.id}-standing",
               "Last seen #{seen}"
             )
    end

    test "spec-11 §7 one that stopped says when it last did, and why", %{conn: conn} do
      key = a_key()
      service = an_approved_service!(["library"], key)
      {:ok, live, _html} = live(conn, ~p"/settings")
      stopped = "#storage-service-#{service.id}-stopped"
      refute has_element?(live, stopped)

      at = ~U[2026-12-01 03:04:00Z]
      stop = %{stopped_at: at, stopped_because: "refused with 400 invalid-request"}
      {:ok, _service} = StorageServices.join(key, Map.merge(said(["library"]), stop))
      _relayed = render(live)

      assert text(live, stopped) ==
               "Last stopped #{Clock.at(at, DateTime.utc_now())} · refused with 400 invalid-request"

      assert has_element?(live, "#storage-service-#{service.id}-standing", "Connected")
    end

    test "spec-11 §7 a file neither read nor sent is listed once, with why it last was not",
         %{conn: conn, configured: configured} do
      id = a_placed_song!(configured)
      :ok = StorageServices.ask(id)
      :ok = StorageServices.want_only([id])
      service = an_approved_service!(["music"])

      assert unread_after(conn, service, id, :missing) =~ "Missing"

      said = "No wav codec tag found for codec pcm_dvd"
      shown = unread_after(conn, service, id, {:unsendable, said})
      assert shown =~ "Sound · Not copied · #{said}"
      refute shown =~ "Missing"
    end

    test "sound that arrives and is not the file's is listed as such",
         %{conn: conn, configured: configured} do
      id = a_placed_song!(configured)
      :ok = StorageServices.want_only([id])
      service = an_approved_service!(["music"])

      {:ok, [work]} = StorageServices.claim(service, service.roots)
      assert {:not_recorded, :another_sound} = send_sound(service, work, "another song")

      {:ok, live, _html} = live(conn, ~p"/settings")
      assert text(live, "#settings-unread-#{id}") =~ "Sound · Doesn't match the file"
    end

    defp a_placed_song!(configured) do
      music = a_root!("music", true)
      Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [music]))
      File.write!(Path.join(music.path, "01.flac"), media!(:flac, tags: %{"album" => "An Album"}))

      now = DateTime.utc_now()
      Adopt.pass(now: now, settle_seconds: 60)
      Adopt.pass(now: DateTime.add(now, 60), settle_seconds: 60)
      assert [{id, :placed}] = Place.place_due(inbox!())
      id
    end

    defp unread_after(conn, service, id, outcome) do
      {:ok, [work]} = StorageServices.claim(service, service.roots)
      :recorded = StorageServices.report(service, work.lease, outcome)

      {:ok, live, _html} = live(conn, ~p"/settings")
      assert text(live, "#settings-unread-heading") == "Not read or copied"
      assert text(live, "#settings-unread-said") == "1"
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
