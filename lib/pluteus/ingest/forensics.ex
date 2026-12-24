defmodule Pluteus.Ingest.Forensics do
  @moduledoc "What the bytes of a file nothing could decode show about why."

  alias Pluteus.Formats
  alias Pluteus.Id3
  alias Pluteus.Storage

  @block 65_536

  @beginning 16

  @doc "What a file's bytes show: its format, size, opening bytes, zero blocks and data extent."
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
