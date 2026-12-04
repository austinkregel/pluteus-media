defmodule Pluteus.LibraryTest do
  @moduledoc """
  The library roots as configured, and whether one may be read ([spec-04] §4.7).

  Not async: each test sets the roots the application is configured with.
  """

  use ExUnit.Case, async: false

  alias Pluteus.Library
  alias Pluteus.Library.Root
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    directory =
      Path.join(System.tmp_dir!(), "pluteus-library-#{System.unique_integer([:positive])}")

    File.mkdir_p!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)

    %{directory: directory}
  end

  defp configure(roots), do: Application.put_env(:pluteus, Library, roots: roots)

  defp a_root(name, path, days \\ 180),
    do: %{name: name, path: path, verification_interval_seconds: days * 86_400}

  describe "roots/0" do
    test "is each root as configured, its path made absolute", %{directory: directory} do
      configure([a_root("music", directory), a_root("shows", Path.join(directory, "shows"), 365)])

      assert [
               %Root{name: "music", path: ^directory, verification_interval_seconds: 15_552_000},
               %Root{name: "shows", verification_interval_seconds: 31_536_000}
             ] = Library.roots()
    end

    test "is nothing where no root is configured" do
      configure([])

      assert Library.roots() == []
    end

    test "refuses a name that is not a plain lowercase word", %{directory: directory} do
      configure([a_root("My Music", directory)])

      assert_raise ArgumentError, ~r/"My Music" is not a library root name/, &Library.roots/0
    end

    test "refuses a relative path" do
      configure([a_root("music", "media/music")])

      assert_raise ArgumentError, ~r/music is not at an absolute path/, &Library.roots/0
    end

    test "refuses an interval that is not a positive number of seconds", %{directory: directory} do
      configure([%{name: "music", path: directory, verification_interval_seconds: 0}])

      assert_raise ArgumentError, ~r/not a positive number of seconds/, &Library.roots/0
    end

    test "refuses a root missing what a root names", %{directory: directory} do
      configure([%{name: "music", path: directory}])

      assert_raise ArgumentError,
                   ~r/names its name, path and verification_interval_seconds/,
                   &Library.roots/0
    end

    test "refuses one name, or one path, configured twice", %{directory: directory} do
      configure([a_root("music", directory), a_root("music", Path.join(directory, "other"))])
      assert_raise ArgumentError, ~r/name "music" is configured twice/, &Library.roots/0

      configure([a_root("music", directory), a_root("shows", directory)])
      assert_raise ArgumentError, ~r/path .* is configured twice/, &Library.roots/0
    end
  end

  test "root!/1 raises for a name no root carries", %{directory: directory} do
    configure([a_root("music", directory)])

    assert %Root{name: "music"} = Library.root!("music")

    assert_raise ArgumentError, ~r/no library root is configured under the name "films"/, fn ->
      Library.root!("films")
    end
  end

  describe "ensure_mounted!/1" do
    test "refuses a root without its sentinel, naming it and saying nothing was read",
         %{directory: directory} do
      configure([a_root("music", directory)])
      root = Library.root!("music")

      refute Library.mounted?(root)

      error = assert_raise NotMountedError, fn -> Library.ensure_mounted!(root) end
      assert error.message =~ "The library root music is not mounted."
      assert error.message =~ "Nothing in it has been read."
      assert error.message =~ directory
    end

    test "passes a root whose sentinel the household placed", %{directory: directory} do
      configure([a_root("music", directory)])
      root = Library.root!("music")

      sentinel = Path.join(directory, Mount.sentinel())
      File.mkdir_p!(Path.dirname(sentinel))
      File.write!(sentinel, "")

      assert Library.mounted?(root)
      assert Library.ensure_mounted!(root) == :ok
    end

    test "a directory of the sentinel's name is not the sentinel", %{directory: directory} do
      configure([a_root("music", directory)])
      File.mkdir_p!(Path.join(directory, Mount.sentinel()))

      refute Library.mounted?(Library.root!("music"))
    end
  end
end
