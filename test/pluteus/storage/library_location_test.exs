defmodule Pluteus.Storage.LibraryLocationTest do
  @moduledoc """
  A location in a library root ([spec-04] §4.7): read through the same function as one
  in primary storage, read only while its root is mounted, and never written, moved or
  removed.

  Not async: the tests configure a root of their own, and one removes its sentinel.
  """

  use ExUnit.Case, async: false

  alias Pluteus.Library
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    root = Path.join(System.tmp_dir!(), "pluteus-root-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)

    Application.put_env(:pluteus, Library,
      roots: [%{name: "music", path: root, verification_interval_seconds: 86_400}]
    )

    # What the household's own tools did: a sentinel placed, and an album filed.
    sentinel = Path.join(root, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    song = Path.join(root, "An Artist/An Album: Live/01 - A Song.flac")
    File.mkdir_p!(Path.dirname(song))
    File.write!(song, "the household's bytes")

    %{root: root, sentinel: sentinel, song: song}
  end

  test "a location names its root and the path within it, whatever the path holds",
       %{song: song} do
    location = Storage.library_location("music", "An Artist/An Album: Live/01 - A Song.flac")

    assert location == "library:music:An Artist/An Album: Live/01 - A Song.flac"
    assert Storage.library?(location)
    refute Storage.library?("a6/89/01a0be32-1836-7158-a1a1-2a24929b8f34")

    assert Storage.path(location) == song
    assert Storage.read(location) == "the household's bytes"
    assert {:ok, %{size: 21}} = Storage.measure(location)
  end

  test "a location names a root that is configured" do
    assert_raise ArgumentError, ~r/no library root is configured under the name "films"/, fn ->
      Storage.library_location("films", "A Film.mkv")
    end

    assert_raise ArgumentError, ~r/no library root is configured under the name "films"/, fn ->
      Storage.path("library:films:A Film.mkv")
    end
  end

  test "a location cannot name anything outside its root" do
    assert_raise ArgumentError, ~r/escapes the library root music/, fn ->
      Storage.path("library:music:../../etc/passwd")
    end
  end

  test "a root whose sentinel is absent is not read, and says so", %{sentinel: sentinel} do
    File.rm!(sentinel)

    error =
      assert_raise NotMountedError, fn ->
        Storage.read("library:music:An Artist/An Album: Live/01 - A Song.flac")
      end

    assert error.message =~ "The library root music is not mounted."
  end

  test "the size and modification time are read as the filesystem reports them",
       %{song: song} do
    File.touch!(song, 1_700_000_000)

    assert Storage.stat("library:music:An Artist/An Album: Live/01 - A Song.flac") ==
             {:ok, %{size: 21, mtime: 1_700_000_000}}
  end

  describe "nothing is written, moved or removed at a library location" do
    setup %{root: root} do
      elsewhere = Path.join(root, "../pluteus-elsewhere-#{System.unique_integer([:positive])}")
      File.write!(elsewhere, "bytes from somewhere else")
      on_exit(fn -> File.rm(elsewhere) end)

      %{elsewhere: elsewhere, location: "library:music:An Artist/An Album: Live/01 - A Song.flac"}
    end

    test "each primitive refuses before touching the file",
         %{song: song, elsewhere: elsewhere, location: location} do
      refusal = ~r/is in the library root music, which the deployment never writes to/

      assert_raise ArgumentError, refusal, fn -> Storage.put(location, "overwritten") end
      assert_raise ArgumentError, refusal, fn -> Storage.rename_in(elsewhere, location) end
      assert_raise ArgumentError, refusal, fn -> Storage.copy_in(elsewhere, location) end
      assert_raise ArgumentError, refusal, fn -> Storage.delete(location) end

      assert File.read!(song) == "the household's bytes"
      assert File.read!(elsewhere) == "bytes from somewhere else"
    end

    test "a new file is not made in a root either", %{elsewhere: elsewhere} do
      location = "library:music:A New Directory/A New File.flac"

      assert_raise ArgumentError, fn -> Storage.put(location, "bytes") end
      assert_raise ArgumentError, fn -> Storage.copy_in(elsewhere, location) end

      refute File.exists?(Storage.path("library:music:A New Directory"))
    end
  end
end
