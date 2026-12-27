defmodule Pluteus.Library.SurroundingsTest do
  @moduledoc "What is read around a root's files is read once while remembered, and what lies around a file has a digest that changes with it."

  use ExUnit.Case, async: true

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Library.Neighbours
  alias Pluteus.Library.Root
  alias Pluteus.Library.Surroundings
  alias Pluteus.Storage.Direct

  setup do
    path = Path.join(System.tmp_dir!(), "pluteus-around-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)

    %{root: %Root{name: "shows", path: path, verification_interval_seconds: 86_400}}
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp named(title), do: "Title: #{title}\n"

  test "spec-04 §4.8 a document is read once for every file of a round, and again in the next",
       %{root: root} do
    filed!(root, "A Show/.plexmatch", named("A Show"))

    Surroundings.remembered([root], fn [remembering] ->
      assert Sidecar.evidence(remembering, "A Show/Season 1/01.mkv") ==
               {:ok, %{category: nil, fields: %{}}}

      filed!(root, "A Show/01.xml", "<movie><title>A Film</title></movie>")

      assert Sidecar.evidence(remembering, "A Show/01.mkv") ==
               {:ok, %{category: nil, fields: %{}}}
    end)

    Surroundings.remembered([root], fn [remembering] ->
      assert {:ok, %{category: "film"}} = Sidecar.evidence(remembering, "A Show/01.mkv")
    end)
  end

  test "roots remember apart, and one that remembers nothing reads each time", %{root: root} do
    other = %{root | name: "films"}

    Surroundings.remembered([root, other], fn [shows, films] ->
      assert Surroundings.once(shows, :title, fn -> 1 end) == 1
      assert Surroundings.once(shows, :title, fn -> 2 end) == 1
      assert Surroundings.once(films, :title, fn -> 3 end) == 3
    end)

    assert Surroundings.once(root, :title, fn -> 4 end) == 4
    assert Surroundings.once(root, :title, fn -> 5 end) == 5
  end

  test "spec-04 §4.8 the digest of what lies around a file changes with its directory, those above and those beneath",
       %{root: root} do
    file = "A Show/Season 1/clip.mkv"
    filed!(root, file, "a clip")
    filed!(root, "Another Show/clip.mkv", "another clip")
    around = fn -> root.path |> Ingest.walk() |> Neighbours.of() |> Neighbours.digest(file, 1) end

    for {changed, bytes} <- [
          {"A Show/Season 1/clip.nfo", "beside"},
          {"A Show/.plexmatch", "above"},
          {"top.nfo", "in the root"},
          {"A Show/Season 1/Extras/Deep/clip.mkv", "beneath"},
          {"A Show/.plexmatch", "above, changed"}
        ] do
      before = around.()
      assert around.() == before
      filed!(root, changed, bytes)
      refute around.() == before, "#{changed} did not change it"
    end

    before = around.()
    filed!(root, "Another Show/clip.nfo", "elsewhere")
    assert around.() == before

    walked = root.path |> Ingest.walk() |> Neighbours.of()
    refute Neighbours.digest(walked, file, 1) == Neighbours.digest(walked, file, 2)
  end

  test "a direct read is as long as was asked for, or as the file", %{root: root} do
    filed!(root, "a.txt", "abcdef")
    path = Path.join(root.path, "a.txt")

    assert {:ok, {{:ok, "abcd"}, {:ok, "ef"}, :eof}} =
             Direct.reading(path, &{Direct.read(&1, 4), Direct.read(&1, 4), Direct.read(&1, 4)})

    assert {:error, :enoent} = Direct.reading(path <> ".gone", &Direct.read(&1, 4))
    assert {:ok, %File.Stat{type: :regular, size: 6}} = Direct.stat(path)
    assert_raise File.Error, fn -> Direct.lstat!(path <> ".gone") end
  end

  test "a link is itself to one call and what it leads to for the other", %{root: root} do
    filed!(root, "a.txt", "abcdef")
    link = Path.join(root.path, "link")
    File.ln_s!(Path.join(root.path, "a.txt"), link)

    assert {:ok, %File.Stat{type: :symlink}} = Direct.lstat(link)
    assert {:ok, %File.Stat{type: :regular}} = Direct.stat(link)
    assert Direct.regular?(link)
  end
end
