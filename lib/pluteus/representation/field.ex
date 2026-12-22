defmodule Pluteus.Representation.Field do
  @moduledoc "One field of a representation: a value, and the state that value is in."

  @states ~w(
    held
    not_held
    not_yet_examined
    attempted_failed
    unknown
    sought_not_found
    known_unknowable
    known_absent
  )a

  @absent @states -- [:held]

  @doc "The states a field may be in."
  @spec states() :: [atom()]
  def states, do: @states

  @doc "The states a field carries where it holds no value."
  @spec absent_states() :: [atom()]
  def absent_states, do: @absent

  @doc "A field holding a value."
  @spec held(term()) :: map()
  def held(value), do: %{"state" => "held", "value" => value}

  @doc "A field holding none, in the state that establishes why."
  @spec absent(atom()) :: map()
  def absent(state) when state in @absent, do: %{"state" => to_string(state)}

  @doc "A field from a value, and the state to report where there is none."
  @spec of(term(), atom()) :: map()
  def of(nil, state), do: absent(state)
  def of([], state), do: absent(state)
  def of(value, _state), do: held(value)
end
