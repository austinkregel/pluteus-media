defmodule Pluteus.Ingest.BesideFilmsTest do
  @moduledoc "What lies beside a film: its notes, and programs that came with it."

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Identify
  alias PluteusWeb.FindingFacts

  @t0 ~U[2026-12-27 12:00:00.000000Z]

  @windows_program "MZ" <>
                     :binary.copy(<<0>>, 58) <>
                     <<64, 0, 0, 0>> <>
                     "PE\0\0" <> <<0x64, 0x86, 1, 0>> <> :binary.copy(<<0>>, 4_096)

  setup do
    %{inbox: inbox!()}
  end

  describe "§5.1 a text file is text however long it is" do
    test "a long note is not a video", %{inbox: inbox} do
      identified = identified!(inbox, "movies/readme.txt", note(200))

      assert %{media_class: :text, streams: [], probe: nil} = identified
    end

    test "a long note in a television directory is no episode", %{inbox: inbox} do
      [note] = ingest!(inbox, %{"tv/A Show/about the show.txt" => note(200)})

      assert %Acquisition{media_class: :text, category: "document"} = note
    end
  end

  describe "§4.6 a plain text file lying with a video is a description" do
    test "beside a film it describes the film", %{inbox: inbox} do
      placed =
        ingest!(inbox, %{
          "movies/A Film/A Film.mkv" => media!(:film),
          "movies/A Film/Torrent downloaded from a site.txt" => note(200)
        })

      film = Enum.find(placed, &(&1.media_class == :video))
      note = Enum.find(placed, &(&1.media_class == :companion))

      assert %Acquisition{companion_kind: "description", category: "description"} = note

      assert Catalog.associated(manifestation_of(note), "description-of") == [
               manifestation_of(film)
             ]

      assert Ingest.findings_for_acquisition(note.id) == []
    end

    test "above a show's seasons it is a description too", %{inbox: inbox} do
      placed =
        ingest!(inbox, %{
          "tv/A Show/A Show, complete.txt" => note(3),
          "tv/A Show/Season 1/A Show - S01E01.mkv" => media!(:film)
        })

      assert %Acquisition{companion_kind: "description"} =
               Enum.find(placed, &(Path.extname(&1.inbox_path) == ".txt"))
    end

    test "a note taken in after its film is a description", %{inbox: inbox} do
      ingest!(inbox, %{"movies/A Film/A Film.mkv" => media!(:film)})
      [note] = ingest!(inbox, %{"movies/A Film/readme.txt" => note(3)})

      assert %Acquisition{companion_kind: "description"} = note
    end

    test "with no video near it, it is a document", %{inbox: inbox} do
      [note] = ingest!(inbox, %{"letters/to Ada.txt" => note(3)})

      assert %Acquisition{media_class: :text, companion_kind: nil, category: "document"} = note
    end

    test "in the inbox's own directory, a film further down makes it no description",
         %{inbox: inbox} do
      placed =
        ingest!(inbox, %{
          "to Ada.txt" => note(3),
          "movies/A Film/A Film.mkv" => media!(:film)
        })

      assert %Acquisition{category: "document"} =
               Enum.find(placed, &(Path.extname(&1.inbox_path) == ".txt"))
    end

    test "a note does not stop a film's document from describing the film", %{inbox: inbox} do
      drop!(inbox, "A Film/film.release.mkv", media!(:film))
      drop!(inbox, "A Film/readme.txt", note(3))
      drop!(inbox, "A Film/movie.xml", "<movie><title>A Film</title></movie>\n")
      acquire_settled!(inbox, @t0)

      assert [%Acquisition{category: "film"}] =
               Ingest.acquisitions_from("A Film/film.release.mkv")
    end

    test "a web shortcut is a description", %{inbox: inbox} do
      shortcut = "[InternetShortcut]\r\nURL=http://example.com/\r\n"

      for name <- ["a site.url", "a site.website"] do
        assert %{companion_kind: "description"} = identified!(inbox, name, shortcut)
      end
    end
  end

  describe "§9 a program is a finding of its own" do
    test "a program under its own name is said to be one, and is left", %{inbox: inbox} do
      drop!(inbox, "A Film/setup.exe", @windows_program)
      [id] = inbox |> acquire_settled!(@t0) |> acquired()

      assert [%{stage: :examine, kind: "program"} = finding] = Ingest.findings_for_acquisition(id)
      assert FindingWords.of(finding).title == "Program"
      assert FindingFacts.facts(finding) == [{"Format", "Windows Portable Executable"}]
      assert File.exists?(Path.join(inbox, "A Film/setup.exe"))
    end

    test "a program named as a film, a subtitle or a note is said to be posing", %{inbox: inbox} do
      for name <- ["A Film.mkv", "A Film.en.srt", "readme.txt", "cover.jpg", "A Film.nfo"] do
        assert {:error, {"program_under_another_name", _detail}} =
                 identify(inbox, name, @windows_program)
      end
    end

    test "a script is a program by its name", %{inbox: inbox} do
      for name <- ["Remove-Dub.sh", "1. Make Single Audio.BAT"] do
        assert {:error, {"program", _detail}} = identify(inbox, name, "echo hello\n")
      end
    end

    test "a program without an extension is a program and not posing", %{inbox: inbox} do
      assert {:error, {"program", _detail}} = identify(inbox, "mkvmerge", @windows_program)
    end

    test "a note that begins with a program's first letters is not called a program",
         %{inbox: inbox} do
      assert {:error, {"undecodable", _detail}} =
               identify(inbox, "about.txt", "MZ is how this note begins.\n")
    end
  end

  defp note(lines) do
    Enum.map_join(1..lines, "", fn line ->
      "Thank you for downloading this release, and please seed it. #{line}\n"
    end)
  end

  defp identified!(inbox, relative, bytes) do
    {:ok, identified} = identify(inbox, relative, bytes)
    identified
  end

  defp identify(inbox, relative, bytes) do
    drop!(inbox, relative, bytes)
    Identify.identify(%Acquisition{inbox_path: relative}, Path.join(inbox, relative))
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Enum.map(ids, &Ingest.get_acquisition!/1)
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
end
