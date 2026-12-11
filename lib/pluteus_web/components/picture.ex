defmodule PluteusWeb.Picture do
  @moduledoc """
  A picture a surface shows, laid over the glyph that stands for it.

  The glyph is always drawn and the image covers it where the picture is held. Where it
  is not, the glyph carries A.8.8's marker for the state of its absence, with the words
  for it read out ([spec-10] §5.3): being made is *not yet examined*, and one a tool
  tried to make and could not is *attempted, failed*. Each is a different fact, and a box
  that showed them alike would tell the household something false.

  Where the surface has no picture to show at all, the glyph is drawn alone: a holding
  with no picture is not missing one.

  The state is the server's, from `PluteusWeb.Pictures`, so the browser is only ever sent
  for an image that is there. An image that is there and then fails to load is a fault,
  and the browser's own mark for a broken image is left to say so.
  """

  use Phoenix.Component

  import PluteusWeb.Icon, only: [icon: 1]

  alias PluteusWeb.Absence

  attr :picture, :map,
    default: nil,
    doc: "what `PluteusWeb.Pictures` says of it, or nil where there is no picture to show"

  attr :loading, :string, default: "lazy", values: ~w(lazy eager)
  attr :id, :string, default: nil

  attr :alt, :string,
    default: "",
    doc: "what the image shows, where it says more than the name beside it already does"

  slot :inner_block, required: true, doc: "the glyph that stands for the image"

  def picture(assigns) do
    ~H"""
    <span class="relative flex size-full items-center justify-center">
      {render_slot(@inner_block)}
      <img
        :if={match?(%{state: {:held, _}}, @picture)}
        id={@id}
        src={@picture.at}
        alt={@alt}
        loading={@loading}
        class="absolute inset-0 size-full object-cover"
      />
      <span
        :if={match?(%{state: {:absent, _}}, @picture)}
        id={@id && "#{@id}-absent"}
        data-state={absent(@picture)}
        class={[
          "absolute bottom-0.5 end-0.5 flex items-center rounded-sm p-0.5",
          "bg-surface-base text-on-surface-muted"
        ]}
      >
        <.icon name={Absence.glyph(absent(@picture))} class="shrink-0" />
        <span class="sr-only">Picture: {Absence.words(absent(@picture))}</span>
      </span>
    </span>
    """
  end

  defp absent(%{state: {:absent, state}}), do: state

  @doc """
  The class colour a glyph for a broad class is drawn in.

  Each is a complete literal: a class assembled from a value generates no rule, and the
  glyph renders colourless with nothing reporting it.
  """
  @spec hue(String.t()) :: String.t()
  def hue("video"), do: "text-class-video"
  def hue("audio"), do: "text-class-audio"
  def hue("image"), do: "text-class-image"
  def hue("text"), do: "text-class-text"
  def hue("software"), do: "text-class-software"
  def hue("package"), do: "text-class-package"
end
