defmodule PluteusWeb.BrowserCase do
  @moduledoc "A test that drives a real browser at a real surface, on one shared sandbox connection."

  use ExUnit.CaseTemplate

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.IngestFixtures
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias PluteusWeb.ConnCase

  using do
    quote do
      import PluteusWeb.BrowserCase

      alias Pluteus.Browser
    end
  end

  @subject "browser@household.test"

  setup tags do
    if tags[:async] do
      raise "a browser-driven test shares one database connection with every process the " <>
              "browser reaches, so it cannot run beside another test"
    end

    actor = Pluteus.DataCase.setup_sandbox(tags)

    principal = Principals.admit(ConnCase.issuer(), @subject)

    actor |> Map.new() |> Map.put(:principal, principal)
  end

  @doc "Where a browser reaches the interface."
  @spec url(String.t()) :: String.t()
  def url(path) do
    port = Application.fetch_env!(:pluteus, PluteusWeb.Endpoint)[:http][:port]

    "http://127.0.0.1:#{port}#{path}"
  end

  @doc "A browser open on a path, signed in on a declared surface."
  @spec open!(String.t(), keyword()) :: Pluteus.Browser.t()
  def open!(path, options \\ []) do
    browser =
      Pluteus.Browser.open(
        url(path),
        Keyword.merge([surface: "near", session: ConnCase.session(@subject)], options)
      )

    on_exit(fn -> Pluteus.Browser.close(browser) end)

    browser
  end

  @doc "Each focusable element in the shell that carries no id, described."
  @spec unidentified(Pluteus.Browser.t()) :: [String.t()]
  def unidentified(browser) do
    Pluteus.Browser.evaluate(browser, """
    const focusable = "a[href], button, input:not([type=hidden]), select, textarea, " +
      "[tabindex]:not([tabindex='-1'])";
    return [...document.querySelector("#shell").querySelectorAll(focusable)]
      .filter((e) => !e.id)
      .map((e) => [
        e.tagName.toLowerCase(),
        (e.getAttribute("aria-label") || e.textContent || "").trim().slice(0, 40),
        "in #" + ((e.closest("[id]") || {}).id || "nothing")
      ].join(" "));
    """)
  end

  @doc "The work id of a two-track release ingested from a real recording."
  @spec a_release!() :: Ecto.UUID.t()
  def a_release! do
    inbox = IngestFixtures.inbox!()
    prefix = IngestFixtures.unique_prefix()

    for {path, bytes} <- %{
          "#{prefix}/album.flac" => IngestFixtures.media!(:flac, duration: 6),
          "#{prefix}/album.cue" => """
          TITLE "Kind of Blue"
          PERFORMER "Miles Davis"
          FILE "album.flac" WAVE
            TRACK 01 AUDIO
              TITLE "So What"
              INDEX 01 00:00:00
            TRACK 02 AUDIO
              TITLE "Freddie Freeloader"
              INDEX 01 00:03:00
          """
        },
        do: IngestFixtures.drop!(inbox, path, bytes)

    ids = inbox |> IngestFixtures.acquire_settled!() |> IngestFixtures.acquired()
    IngestFixtures.place_all!(inbox)
    Normalize.normalize_due()

    album = ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.find(&(&1.media_class == :audio))
    release = Repo.get!(DigitalItem, album.digital_item_id).manifestation_id

    [expression | _rest] = Catalog.expressions_in(release)
    expression.work_id
  end

  @doc "A browser with a release playing from its row, awaited until the medium has begun."
  @spec playing!(Ecto.UUID.t()) :: Pluteus.Browser.t()
  def playing!(release) do
    browser = open!("/everything?category=album")

    Pluteus.Browser.click(browser, "#play-#{release}")

    Pluteus.Browser.await(browser, """
    const m = document.querySelector("#transport-medium");
    return !!m && !m.paused && m.currentTime > 0.3;
    """)

    browser
  end

  @doc "A named work of a category, written as the acting principal."
  @spec holding!(Ecto.UUID.t(), String.t(), String.t()) :: Ecto.UUID.t()
  def holding!(principal_id, name, category) do
    Actor.as(principal_id, fn ->
      {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: name, provenance: :automatic})
      {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)
      work.id
    end)
  end
end
