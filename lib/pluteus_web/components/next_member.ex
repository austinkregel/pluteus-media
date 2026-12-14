defmodule PluteusWeb.NextMember do
  @moduledoc """
  The offer of the next member, where one thing has played through and another follows it
  ([spec-10] §12.4).

  It carries how long it has left before it acts, since something about to happen by itself
  has to be seen coming, and a way to stop it. Taking it is the one press that starts the
  next playing: the interval running out moves on and leaves it paused.

  Moving on by itself is auto-advance, which §17.8 has reduced motion disable whatever else
  is set. Under it the offer stands until it is taken or declined, and counts nothing.

  Shared by the transport and by a surface holding its own medium, so the offer reads and
  acts the same wherever something ends.
  """

  use PluteusWeb, :html

  alias Pluteus.Continuity.Registry, as: Continuity
  alias Pluteus.Preferences

  @doc """
  Whether this principal is offered the next member at all, which they may turn off.
  """
  @spec wanted?(Ecto.UUID.t()) :: boolean()
  def wanted?(principal_id), do: Preferences.held(principal_id, "next_member_offer") == "on"

  @doc """
  How many seconds the offer stands before it acts, or nil where it acts only when taken.

  `still?` is whether the browser asks for reduced motion, which is what a principal who
  left the preference to the system is answered by.
  """
  @spec seconds(Ecto.UUID.t(), boolean()) :: pos_integer() | nil
  def seconds(principal_id, still?) do
    case Preferences.held(principal_id, "motion") do
      "reduced" -> nil
      "system" when still? -> nil
      _moving -> div(Continuity.next_member_offer_ms(), 1000)
    end
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :seconds, :any, required: true, doc: "how long it has left, or nil where it only waits"

  attr :missing, :integer,
    default: 0,
    doc: "how many members between this one and the next there is nothing to play of"

  attr :take, :string, required: true, doc: "the event taking it sends"
  attr :cancel, :string, required: true, doc: "the event declining it sends"

  def offer(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex flex-wrap items-center gap-3 rounded-md px-3 py-2",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-overlay"
      ]}
    >
      <%!-- Written compactly and kept from the formatter: a line break beside the name is a
            space before the comma that follows it. --%>
      <p class="min-w-0 grow text-body-sm text-on-surface-strong" phx-no-format>Next: <bdi>{@name}</bdi>{counted(@seconds)}<span :if={@missing > 0} id={"#{@id}-missing"} class="block text-on-surface-muted">{passed_over(@missing)}</span></p>

      <.button type="button" id={"#{@id}-take"} phx-click={@take} variant="strong" class="shrink-0">
        Play it now
      </.button>

      <.button type="button" id={"#{@id}-cancel"} phx-click={@cancel} variant="bare" class="shrink-0">
        Stop here
      </.button>
    </div>
    """
  end

  defp counted(nil), do: ""
  defp counted(1), do: ", in 1 second"
  defp counted(seconds), do: ", in #{seconds} seconds"

  defp passed_over(1), do: "The one before it cannot be played."
  defp passed_over(count), do: "The #{count} before it cannot be played."
end
