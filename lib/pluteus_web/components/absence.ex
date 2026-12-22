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

  @established [
    {"held", "Held", "the value is known"},
    {"not_held", "Not held", "the household does not have the thing"},
    {"not_yet_examined", "Not yet examined", "no tool has looked"},
    {"attempted_failed", "Attempted, failed", "a tool looked and could not"},
    {"unknown", "Unknown", "a source was consulted and stated none"}
  ]

  @asserted [
    {"sought_not_found", "Sought, not found", "a person looked; it may be findable later"},
    {"known_unknowable", "Known unknowable", "it will not be recovered"},
    {"known_absent", "Known absent", "the thing positively does not exist"}
  ]

  @doc "The states the catalogue establishes, with their names and meanings."
  @spec established() :: [{String.t(), String.t(), String.t()}]
  def established, do: @established

  @doc "The states only a person asserts, with their names and meanings."
  @spec asserted() :: [{String.t(), String.t(), String.t()}]
  def asserted, do: @asserted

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
