defmodule Pluteus.Presentation.Orientation do
  @moduledoc "The orientation a still image states about itself."

  alias Pluteus.Exif

  @doc "How much of a file's head carries the orientation."
  @spec head_bytes() :: pos_integer()
  def head_bytes, do: Exif.head_bytes()

  @doc "The orientation these bytes state, from 1 to 8, or nil where they state none or an unreadable one."
  @spec of(binary()) :: 1..8 | nil
  def of(bytes) when is_binary(bytes) do
    case Exif.orientation(bytes) do
      {:ok, stated} -> stated
      :none -> nil
      {:error, _unreadable} -> nil
    end
  end

  @doc "Whether applying an orientation exchanges an image's width and height."
  @spec turns?(1..8 | nil) :: boolean()
  def turns?(orientation), do: orientation in 5..8
end
