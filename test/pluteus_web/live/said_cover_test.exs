defmodule PluteusWeb.SaidCoverTest do
  @moduledoc "A book on the pages that list it, once a picture is said to be its cover."

  use PluteusWeb.ConnCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Presentation
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount
  alias Pluteus.Workers.GeneratePresentationAsset
  alias Pluteus.Workers.NormalizeHoldings

  @moduletag :no_actor

  @t0 ~U[2027-01-01 12:00:00.000000Z]

  setup %{conn: conn} do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    path = Path.join(System.tmp_dir!(), "pluteus-books-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(path) end)
    filed!(path, Mount.sentinel(), "")

    Application.put_env(:pluteus, Library,
      roots: [%{name: "books", path: path, verification_interval_seconds: 86_400}],
      adopt_budget_seconds: 240
    )

    %{conn: conn |> signed_in_as(a_subject()) |> on_a_surface(), books: path}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp held!(path), do: Repo.get_by!(Acquisition, inbox_path: path)

  defp manifestation_of(path),
    do: Repo.get!(DigitalItem, held!(path).digital_item_id).manifestation_id

  test "spec-04 §4.6 the book placed from The Moonstone.epub shows The Moonstone.jpg once it is said to be a cover",
       %{conn: conn, books: books} do
    filed!(books, "The Moonstone.epub", epub(package([{"moonstone", ~s(id="moonstone")}])))
    filed!(books, "The Woman in White.epub", epub(package([{"white", ~s(id="white")}])))
    filed!(books, "The Moonstone.jpg", media!(:jpeg))

    Adopt.pass(now: @t0, settle_seconds: 60)
    Adopt.pass(now: DateTime.add(@t0, 60, :second), settle_seconds: 60)
    Place.place_due(inbox!())

    book = "The Moonstone.epub" |> manifestation_of() |> Catalog.work_of()
    other = "The Woman in White.epub" |> manifestation_of() |> Catalog.work_of()
    listing = ~p"/everything?#{[category: "ebook"]}"

    {:ok, live, _html} = live(conn, listing)
    assert has_element?(live, ~s{a[href="/works/#{book}/read"]})
    refute has_element?(live, "#cover-#{book}")
    refute has_element?(live, "#cover-#{book}-absent")

    {:ok, member} = Principals.create_principal(%{role: "member"})
    picture = held!("The Moonstone.jpg").id

    finding =
      Repo.one!(from f in Finding, where: f.acquisition_id == ^picture and is_nil(f.cleared_at))

    {:ok, run} = SayKind.start(member.id, "cover_art", [finding.id])
    assert SayKind.round() == :done
    assert %{added: 1} = SayKind.progress(run.id)

    cover = manifestation_of("The Moonstone.jpg")
    {:ok, live, _html} = live(conn, listing)
    assert has_element?(live, "#cover-#{book}-absent")

    :ok = perform_job(NormalizeHoldings, %{})

    assert [%{args: args}] =
             Enum.filter(
               all_enqueued(worker: GeneratePresentationAsset),
               &match?(%{"subject_id" => ^cover, "profile" => "image-320"}, &1.args)
             )

    :ok = perform_job(GeneratePresentationAsset, args)
    made = Presentation.get(cover, "image-320")
    on_exit(fn -> Storage.delete(made.location) end)

    {:ok, live, _html} = live(conn, listing)

    assert has_element?(
             live,
             ~s|img#cover-#{book}[src="/manifestations/#{cover}/presentation/image-320"]|
           )

    refute has_element?(live, "#cover-#{other}")
    refute has_element?(live, "#cover-#{other}-absent")

    response = get(conn, "/manifestations/#{cover}/presentation/image-320")
    assert <<0xFF, 0xD8, _jpeg::binary>> = response(response, 200)
  end
end
