defmodule PluteusWeb.Standing do
  @moduledoc "What the household knows of a holding's bytes, as one badge."

  use PluteusWeb, :html

  @doc "The classes a status word is washed in."
  @spec wash(:error | :warning | :success | :info) :: [String.t()]
  def wash(status) do
    [
      "inline-flex items-center gap-1 whitespace-nowrap rounded-full px-3 text-body-sm font-medium",
      "border-[length:var(--sys-border-width-hairline)] border-transparent",
      ground(status)
    ]
  end

  defp ground(:error), do: "bg-wash-error text-on-wash-error"
  defp ground(:warning), do: "bg-wash-warning text-on-wash-warning"
  defp ground(:success), do: "bg-wash-success text-on-wash-success"
  defp ground(:info), do: "bg-wash-info text-on-wash-info"

  @doc "The classes an expected status is said in."
  @spec quiet() :: String.t()
  def quiet,
    do: "inline-flex items-center gap-1 whitespace-nowrap text-body-sm text-on-surface-muted"

  attr :standing, :any, required: true, doc: "`Pluteus.Assets.standing/2`'s answer, or :checking"
  attr :id, :string, required: true

  def badge(%{standing: :checking} = assigns) do
    ~H"""
    <span id={@id} class={quiet()}>
      <.icon name="hero-arrow-path-micro" /> Checking
    </span>
    """
  end

  def badge(%{standing: %{state: :verified}} = assigns) do
    ~H"""
    <span id={@id} class={quiet()}>
      <.icon name="hero-shield-check-micro" /> Verified
    </span>
    """
  end

  def badge(%{standing: %{state: :unverified}} = assigns) do
    ~H"""
    <span id={@id} class={[wash(:warning), "py-1"]}>
      <.icon name="integrity-overdue-micro" /> Unverified
    </span>
    """
  end

  def badge(%{standing: %{state: state}} = assigns) when state in [:mismatched, :unreadable] do
    ~H"""
    <.link id={@id} navigate={~p"/findings"} class={[wash(:error), "min-h-control-height"]}>
      <.icon name="hero-exclamation-circle-micro" /> {damaged(@standing.state)}
    </.link>
    """
  end

  defp damaged(:mismatched), do: "Bytes changed"
  defp damaged(:unreadable), do: "Unreadable"
end
