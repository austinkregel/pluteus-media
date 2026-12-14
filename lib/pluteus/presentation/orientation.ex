defmodule Pluteus.Presentation.Orientation do
  @moduledoc """
  The orientation a still image states about itself, and the check on its application
  ([spec-10] §11.2, criterion 29).

  Every derivative has its orientation applied and its metadata removed
  (`-map_metadata -1`), so no consumer rotates it again. ffmpeg applies a JPEG's EXIF
  orientation on input; `-noautorotate` turns that off, and no filter is added for it.

  `of/1` reads the stated orientation back from bytes. `turns?/1` says whether that
  orientation exchanges width and height, which the derivative is checked against.
  """

  alias Pluteus.Exif

  @doc """
  How much of a file's head carries the orientation, where one is stated.
  """
  @spec head_bytes() :: pos_integer()
  def head_bytes, do: Exif.head_bytes()

  @doc """
  The orientation these bytes state, from 1 to 8, or nil where they state none or state
  one that cannot be read. nil is treated as upright.
  """
  @spec of(binary()) :: 1..8 | nil
  def of(bytes) when is_binary(bytes) do
    case Exif.orientation(bytes) do
      {:ok, stated} -> stated
      :none -> nil
      {:error, _unreadable} -> nil
    end
  end

  @doc """
  Whether applying an orientation exchanges an image's width and height.

  Five through eight are the quarter turns and their mirrors; one through four leave
  the axes where they are.
  """
  @spec turns?(1..8 | nil) :: boolean()
  def turns?(orientation), do: orientation in 5..8
end
