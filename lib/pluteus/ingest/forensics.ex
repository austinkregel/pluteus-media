defmodule Pluteus.Ingest.Forensics do
  @moduledoc """
  What the bytes of a file nothing could decode show about why (spec-04 §9).

  A media reader refuses a truncated download, a web page saved under a track's name and
  a damaged file in the same words. The bytes tell them apart: what format they are an
  instance of, how the file begins, how much of it was never written, and where what was
  written starts and stops.

  The file is only read, in blocks, and nothing in it is interpreted beyond its format's
  signature: what refused to decode may have been made to harm whatever decodes it.
  """

  alias Pluteus.Formats
  alias Pluteus.Id3
  alias Pluteus.Storage

  # How much is read at once, and the shortest stretch of zeros counted as holding
  # nothing. Zeros are ordinary inside media, and a block of them this long is not.
  @block 65_536

  # Enough of a file's start to hold the signatures most formats open with.
  @beginning 16

  @doc """
  What a file's bytes show:

    * `"format"` — PRONOM's name for the format its content matches, or nil where none does
    * `"size"` — its length in bytes
    * `"begins"` — its first bytes, as hex
    * `"empty"` — how many of its bytes are in blocks holding only zeros. Those inside an
      ID3v2 tag at its head are left out: a tagger pads a tag with zeros on purpose, by
      megabytes in some files, so that the tag can grow without moving the sound
    * `"data_from"` — where its first byte that is not zero is, or nil where there is none
    * `"data_to"` — where its last such byte ends, or nil where there is none

  The keys are strings because a finding's detail is read back with string keys.
  """
  @spec examine(Path.t()) :: %{String.t() => term()}
  def examine(path) do
    {:ok, format} = Formats.name_file(path)
    tag = path |> Storage.leading_file(10) |> tag_length()
    read = path |> File.stream!(@block) |> Enum.reduce(nothing_read(), &read(&1, &2, tag))

    %{
      "format" => format,
      "size" => read.size,
      "begins" => Base.encode16(read.begins, case: :lower),
      "empty" => read.empty,
      "data_from" => read.data_from,
      "data_to" => read.data_to
    }
  end

  defp nothing_read, do: %{size: 0, begins: "", empty: 0, data_from: nil, data_to: nil}

  # A tag whose size cannot be read says nothing of where it ends, so nothing in the file is
  # known to be its padding.
  defp tag_length(head) do
    case Id3.tag_bytes(head) do
      {:ok, length} -> length
      :none -> 0
      {:error, _unreadable} -> 0
    end
  end

  defp read(block, read, tag) do
    length = byte_size(block)
    zeros = :binary.copy(<<0>>, length)

    read =
      if read.size == 0,
        do: %{read | begins: binary_part(block, 0, min(length, @beginning))},
        else: read

    read =
      cond do
        block != zeros -> data(read, block, zeros)
        read.size + length <= tag -> read
        true -> %{read | empty: read.empty + length}
      end

    %{read | size: read.size + length}
  end

  defp data(read, block, zeros) do
    leading = :binary.longest_common_prefix([block, zeros])
    trailing = :binary.longest_common_suffix([block, zeros])

    %{
      read
      | data_from: read.data_from || read.size + leading,
        data_to: read.size + byte_size(block) - trailing
    }
  end
end
