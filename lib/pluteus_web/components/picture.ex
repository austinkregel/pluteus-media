defmodule PluteusWeb.Picture do
  @moduledoc "A picture a surface shows, laid over the glyph that stands for it."

  use Phoenix.Component

  import PluteusWeb.Icon, only: [icon: 1]

  alias PluteusWeb.Absence

  attr :picture, :map,
    default: nil,
    doc: "the picture's state, or nil"

  attr :loading, :string, default: "lazy", values: ~w(lazy eager)
  attr :id, :string, default: nil

  attr :alt, :string,
    default: "",
    doc: "the image's description"

  slot :inner_block, required: true, doc: "the glyph"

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

  @doc "The class colour a glyph for a broad class is drawn in."
  @spec hue(String.t()) :: String.t()
  def hue("video"), do: "text-class-video"
  def hue("audio"), do: "text-class-audio"
  def hue("image"), do: "text-class-image"
  def hue("text"), do: "text-class-text"
  def hue("software"), do: "text-class-software"
  def hue("package"), do: "text-class-package"
end
