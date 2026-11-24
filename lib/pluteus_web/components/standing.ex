defmodule PluteusWeb.Standing do
  @moduledoc """
  What the household knows of a holding's bytes, as one badge ([spec-10] §16.2, §16.3):
  intact, not known to be intact, damaged, or being checked now.

  Not knowing is a third state and is never drawn as sound (§16.3), so *unverified* takes
  an outline and its own glyph rather than the success hue. Damage leads to the findings
  surface, where what to do about it is decided. *Checking* is neither: a check is waiting
  or running, and what it finds replaces the badge when it finishes.
  """

  use PluteusWeb, :html

  attr :standing, :any, required: true, doc: "`Pluteus.Assets.standing/2`'s answer, or :checking"
  attr :id, :string, required: true

  def badge(%{standing: :checking} = assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "inline-flex items-center gap-1 whitespace-nowrap rounded-full bg-surface-overlay px-3 py-1",
        "text-body-sm text-on-surface-strong",
        "border-[length:var(--sys-border-width-component)] border-border-strong"
      ]}
    >
      <.icon name="hero-arrow-path-micro" /> Checking
    </span>
    """
  end

  def badge(%{standing: %{state: :verified}} = assigns) do
    ~H"""
    <span
      id={@id}
      class="inline-flex items-center gap-1 whitespace-nowrap rounded-full bg-status-success px-3 py-1 text-body-sm text-on-status-success forced-color-adjust-none"
    >
      <.icon name="hero-shield-check-micro" /> Verified
    </span>
    """
  end

  def badge(%{standing: %{state: :unverified}} = assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "inline-flex items-center gap-1 whitespace-nowrap rounded-full px-3 py-1 text-body-sm text-on-surface-strong",
        "border-[length:var(--sys-border-width-hairline)] border-border-strong"
      ]}
    >
      <.icon name="integrity-overdue-micro" /> Unverified
    </span>
    """
  end

  def badge(%{standing: %{state: state}} = assigns) when state in [:mismatched, :unreadable] do
    ~H"""
    <.link
      id={@id}
      navigate={~p"/findings"}
      class="inline-flex min-h-target-touch items-center gap-1 whitespace-nowrap rounded-full bg-status-error px-3 text-body-sm text-on-status-error forced-color-adjust-none"
    >
      <.icon name="hero-exclamation-circle-micro" /> {damaged(@standing.state)}
    </.link>
    """
  end

  defp damaged(:mismatched), do: "Its bytes have changed"
  defp damaged(:unreadable), do: "Its bytes could not be read"
end
