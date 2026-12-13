defmodule Pluteus.Ingest.ForensicsTest do
  @moduledoc """
  What the bytes of a file nothing could decode show (spec-04 §9, criterion 50).
  """

  use ExUnit.Case, async: true

  import Pluteus.IngestFixtures, only: [undecodable: 1]

  alias Pluteus.Ingest.Forensics

  @block 65_536

  test "a download cut short shows how much was never written, and where the data is" do
    written = "data" <> undecodable(1_000) <> "end"
    from = 3 * @block + 10

    shown =
      examine(zeros(from) <> written <> zeros(2 * @block - 10 - byte_size(written)) <> zeros(700))

    assert shown["size"] == 5 * @block + 700
    assert shown["data_from"] == from
    assert shown["data_to"] == from + byte_size(written)

    # The block the data is in is not an empty one, for all the zeros in it.
    assert shown["empty"] == 4 * @block + 700
    assert shown["begins"] == String.duplicate("00", 16)
    assert shown["format"] == nil
  end

  test "data in two places starts where the first begins and stops where the last ends" do
    shown = examine("first" <> zeros(4 * @block) <> "last")

    assert shown["data_from"] == 0
    assert shown["data_to"] == shown["size"]
    assert shown["empty"] == 3 * @block
  end

  test "the zeros a tag is padded with are not empty, and those after it are" do
    # An ID3v2.3 tag of four blocks, its size written seven bits to a byte.
    size = 4 * @block - 10
    <<a::7, b::7, c::7, d::7>> = <<size::28>>
    tag = <<"ID3", 3, 0, 0, a, b, c, d>> <> "TIT2" <> zeros(size - 4)

    assert examine(tag <> undecodable(500))["empty"] == 0
    assert examine(tag <> zeros(2 * @block) <> undecodable(500))["empty"] == 2 * @block
  end

  test "a web page saved under a track's name is named as one" do
    shown = examine("<!DOCTYPE html>\n<html><head><title>A shop</title></head></html>\n")

    assert shown["format"] == "Hypertext Markup Language"
    assert shown["begins"] == Base.encode16("<!DOCTYPE html>\n", case: :lower)
    assert shown["empty"] == 0
  end

  test "a file of zeros holds no data" do
    assert %{"size" => 100, "empty" => 100, "data_from" => nil, "data_to" => nil} =
             examine(zeros(100))
  end

  defp zeros(count), do: :binary.copy(<<0>>, count)

  defp examine(bytes) do
    path =
      Path.join(System.tmp_dir!(), "pluteus-forensics-#{System.unique_integer([:positive])}")

    File.write!(path, bytes)
    on_exit(fn -> File.rm!(path) end)

    Forensics.examine(path)
  end
end
