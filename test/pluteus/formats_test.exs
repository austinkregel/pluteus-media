defmodule Pluteus.FormatsTest do
  @moduledoc "A large file's format is identified from its two ends, and a container's from what it holds."

  use ExUnit.Case, async: true

  import Pluteus.IngestFixtures, only: [media!: 2]

  alias Pluteus.Formats

  @padding 4 * 1_048_576

  setup do
    directory = Path.join(System.tmp_dir!(), "formats-#{System.unique_integer([:positive])}")
    File.mkdir_p!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)
    %{directory: directory}
  end

  defp filed!(directory, name, bytes) do
    path = Path.join(directory, name)
    File.write!(path, bytes)
    path
  end

  test "a large recording is identified as the small one it begins with", %{directory: directory} do
    bytes = media!(:flac, [])
    padded = [bytes, :binary.copy(<<0>>, @padding)]

    assert {:ok, "fmt/279"} = Formats.identify_file(filed!(directory, "a.flac", bytes))
    assert {:ok, "fmt/279"} = Formats.identify_file(filed!(directory, "b.flac", padded))
  end

  test "a signature at the end of a large file is found", %{directory: directory} do
    document = ["%PDF-1.4\n", :binary.copy("0", @padding), "\n%%EOF\n"]
    assert {:ok, "fmt/18"} = Formats.identify_file(filed!(directory, "a.pdf", document))
  end

  test "a large container is identified from what it holds", %{directory: directory} do
    entries = [
      {~c"mimetype", "application/epub+zip"},
      {~c"META-INF/container.xml",
       ~s(<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"/>)},
      {~c"pages.bin", :crypto.strong_rand_bytes(@padding)}
    ]

    {:ok, {_name, bytes}} =
      :zip.create(~c"book.epub", entries, [:memory, {:uncompress, [~c".bin"]}])

    {:ok, small} = :zip.create(~c"book.epub", Enum.take(entries, 2), [:memory])

    whole = Formats.identify_file(filed!(directory, "small.epub", elem(small, 1)))
    assert {:ok, "fmt/483"} = whole
    assert Formats.identify_file(filed!(directory, "large.epub", bytes)) == whole
  end

  test "nothing is left behind where a large file has no known format", %{directory: directory} do
    name = "unknown-#{System.unique_integer([:positive])}"
    path = filed!(directory, name, :binary.copy(<<0, 1, 254, 255>>, div(@padding, 4)))

    assert Formats.identify_file(path) == {:ok, Formats.unknown()}
    assert Path.wildcard(Path.join(System.tmp_dir!(), "ends-*/#{name}")) == []
  end
end
