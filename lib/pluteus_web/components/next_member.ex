defmodule PluteusWeb.NextMember do
  @moduledoc "The offer of the next member, once one thing has finished playing."

  use PluteusWeb, :html

  alias Pluteus.Continuity.Registry, as: Continuity
  alias Pluteus.Preferences

  @doc "Whether this principal is offered the next member."
  @spec wanted?(Ecto.UUID.t()) :: boolean()
  def wanted?(principal_id), do: Preferences.held(principal_id, "next_member_offer") == "on"

  @doc "The seconds the offer stands before it acts, or nil where it waits to be taken."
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
  attr :seconds, :any, required: true, doc: "the seconds left, or nil"

  attr :missing, :integer,
    default: 0,
    doc: "the members between this one and the next with nothing to play"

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
      <p class="min-w-0 grow text-body-sm text-on-surface-strong" phx-no-format>Next: <bdi>{@name}</bdi>{counted(@seconds)}<span :if={@missing > 0} id={"#{@id}-missing"} class="block text-on-surface-muted">{passed_over(@missing)}</span></p>

      <.button type="button" id={"#{@id}-take"} phx-click={@take} variant="primary" class="shrink-0">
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

  @doc "The count of members passed over before the next."
  @spec passed_over(pos_integer()) :: String.t()
  def passed_over(count), do: "#{count} before it not playable"
end
