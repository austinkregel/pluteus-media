defmodule PluteusWeb.FindingPictureTest do
  @moduledoc "What is served of a file whose kind is undecided: its picture, to a person signed in, and nothing else."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.FindingFixtures
  import Pluteus.IngestFixtures, only: [inbox!: 0, media!: 1, unique_prefix: 0]

  alias Pluteus.Ingest
  alias Pluteus.Library
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount

  @svg ~s|<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>|

  setup %{conn: conn} do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    path = Path.join(System.tmp_dir!(), "pluteus-books-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    on_exit(fn -> File.rm_rf!(path) end)

    Application.put_env(:pluteus, Library,
      roots: [%{name: "books", path: path, verification_interval_seconds: 86_400}],
      adopt_budget_seconds: 240
    )

    %{signed_out: conn, conn: signed_in_as(conn, a_subject()), books: path}
  end

  defp filed!(books, relative, bytes) do
    file = Path.join(books, relative)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, bytes)
    %File.Stat{size: size, mtime: mtime} = File.stat!(file, time: :posix)

    "books"
    |> lying!(relative)
    |> Ecto.Changeset.change(size: size, mtime: mtime)
    |> Repo.update!()
  end

  defp undecided!(acquisition, detail \\ %{}),
    do: found!("category_undecided", acquisition, detail)

  defp picture(conn, finding), do: get(conn, "/findings/#{finding.id}/picture")

  describe "a picture no kind is decided for" do
    test "is served from its library by the finding about it, and cannot act on the page that shows it",
         %{conn: conn, books: books} do
      bytes = media!(:jpeg)
      finding = books |> filed!("An Author/A Tale.jpg", bytes) |> undecided!()

      answered = picture(conn, finding)

      assert response(answered, 200) == bytes
      assert get_resp_header(answered, "content-type") == ["image/jpeg"]
      assert get_resp_header(answered, "x-content-type-options") == ["nosniff"]

      assert get_resp_header(answered, "content-security-policy") == [
               "default-src 'none'; sandbox"
             ]

      assert get_resp_header(answered, "cross-origin-resource-policy") == ["same-origin"]
    end

    test "is served from primary storage and from the inbox it has not left", %{conn: conn} do
      bytes = media!(:png)
      stored = arrived!("a folder/plate.png")
      :ok = Storage.put(stored.location, bytes)
      on_exit(fn -> Storage.delete(stored.location) end)

      inbox = inbox!()
      File.write!(Path.join(inbox, "plate.png"), bytes)

      waiting =
        "#{Path.basename(inbox)}/plate.png"
        |> arrived!()
        |> Ecto.Changeset.change(state: :recorded, size: nil, digest: nil, digest_algorithm: nil)
        |> Repo.update!()

      for acquisition <- [stored, waiting] do
        answered = conn |> picture(undecided!(acquisition))
        assert response(answered, 200) == bytes
        assert get_resp_header(answered, "content-type") == ["image/png"]
      end
    end

    test "is known by its bytes, whatever its name or its finding says",
         %{conn: conn, books: books} do
      for {bytes, media_type} <- [
            {"GIF89a" <> <<1, 0, 1, 0>>, "image/gif"},
            {"RIFF" <> <<4::little-32>> <> "WEBPVP8 ", "image/webp"}
          ] do
        finding =
          books
          |> filed!("#{unique_prefix()}.svg", bytes)
          |> undecided!(%{"format" => "fmt/92", "media_class" => "image"})

        answered = picture(conn, finding)
        assert response(answered, 200) == bytes
        assert get_resp_header(answered, "content-type") == [media_type]
      end
    end
  end

  describe "nothing is served" do
    test "to anyone signed out", %{signed_out: signed_out, books: books} do
      finding = books |> filed!("A Tale.jpg", media!(:jpeg)) |> undecided!()

      answered = picture(signed_out, finding)

      assert json_response(answered, 401)
    end

    test "for a finding that does not exist, or that is named by anything but its id",
         %{conn: conn, books: books} do
      filed!(books, "A Tale.jpg", media!(:jpeg))

      for named <- [
            Ecto.UUID.generate(),
            "A%20Tale.jpg",
            "..%2F..%2Fetc%2Fpasswd",
            "library:books:A%20Tale.jpg"
          ],
          do: assert(conn |> get("/findings/#{named}/picture") |> json_response(404))
    end

    test "for a finding of another kind, one cleared, or a file with a holding",
         %{conn: conn, books: books} do
      bytes = media!(:jpeg)
      unread = books |> filed!("one.jpg", bytes) |> then(&found!("undecodable", &1))

      cleared = books |> filed!("two.jpg", bytes) |> undecided!()
      {:ok, _} = Ingest.clear_finding(cleared.id, Pluteus.Principals.system!().id)

      placed = filed!(books, "three.jpg", bytes)
      held = undecided!(placed)
      place!(placed, "scan")

      for finding <- [unread, cleared, held],
          do: assert(conn |> picture(finding) |> json_response(404))
    end

    test "of an SVG, a page, a document or an empty file, whatever its name",
         %{conn: conn, books: books} do
      for bytes <- [@svg, "<!DOCTYPE html><script>alert(1)</script>", "%PDF-1.7\n", "", "RIFF"] do
        finding =
          books
          |> filed!("#{unique_prefix()}.png", bytes)
          |> undecided!(%{"format" => "fmt/11", "media_class" => "image"})

        answered = picture(conn, finding)
        assert json_response(answered, 404)
      end
    end

    test "of a file other than the one recorded, or of none", %{conn: conn, books: books} do
      replaced = books |> filed!("one.jpg", media!(:jpeg)) |> undecided!()
      File.write!(Path.join(books, "one.jpg"), media!(:png))

      gone = books |> filed!("two.jpg", media!(:jpeg)) |> undecided!()
      File.rm!(Path.join(books, "two.jpg"))

      for finding <- [replaced, gone],
          do: assert(conn |> picture(finding) |> json_response(404))
    end

    test "through a link left in the inbox in a file's place", %{conn: conn, books: books} do
      File.write!(Path.join(books, "elsewhere.png"), media!(:png))
      inbox = inbox!()
      File.ln_s!(Path.join(books, "elsewhere.png"), Path.join(inbox, "plate.png"))
      File.ln_s!(books, Path.join(inbox, "folder"))

      for name <- ["plate.png", "folder/elsewhere.png", "absent.png"] do
        finding =
          "#{Path.basename(inbox)}/#{name}"
          |> arrived!()
          |> Ecto.Changeset.change(
            state: :recorded,
            size: nil,
            digest: nil,
            digest_algorithm: nil
          )
          |> Repo.update!()
          |> undecided!()

        assert conn |> picture(finding) |> json_response(404)
      end
    end
  end
end
