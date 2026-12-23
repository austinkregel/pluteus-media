defmodule PluteusWeb.Absence do
  @moduledoc "The words an absent value is said in, and how a surface says them."

  use PluteusWeb, :html

  @words %{
    "not_held" => "not held",
    "not_yet_examined" => "not yet examined",
    "attempted_failed" => "attempted, failed",
    "unknown" => "unknown",
    "sought_not_found" => "sought, not found",
    "known_unknowable" => "known unknowable",
    "known_absent" => "known absent"
  }

  @doc "The words a state is said in."
  @spec words(String.t()) :: String.t()
  def words(state), do: Map.fetch!(@words, state)

  @doc "Every state these words cover."
  @spec states() :: [String.t()]
  def states, do: @words |> Map.keys() |> Enum.sort()

  @doc "The name of the marker for a state."
  @spec glyph(String.t()) :: String.t()
  def glyph(state) do
    _worded = words(state)

    "state-" <> String.replace(state, "_", "-") <> "-micro"
  end

  @doc "An absence in words, with the marker for its state."
  attr :state, :string, required: true
  attr :class, :any, default: nil

  def statement(assigns) do
    ~H"""
    <span class={["inline-flex items-center gap-1 text-on-surface-muted", @class]}>
      <.icon name={glyph(@state)} class="shrink-0" />{words(@state)}
    </span>
    """
  end

  @doc "A field's value where it is held, and its absence in words where it is not."
  attr :field, :map, required: true
  slot :inner_block, required: true

  def field(assigns) do
    ~H"""
    <span :if={@field["state"] == "held"}>{render_slot(@inner_block)}</span>
    <.statement :if={@field["state"] != "held"} state={@field["state"]} />
    """
  end
end
