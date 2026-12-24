defmodule Pluteus.Continuity.Registry do
  @moduledoc "The continuity values: resume thresholds, reporting and inactivity intervals."

  alias Pluteus.Registry

  @source "continuity"

  @doc "The resume thresholds for a category."
  @spec resume_threshold(String.t()) :: map()
  def resume_threshold(category), do: Map.fetch!(fetch("resume_thresholds"), category)

  @doc "Whether a category keeps a resume position."
  @spec keeps_position?(String.t()) :: boolean()
  def keeps_position?(category), do: resume_threshold(category)["regime"] != "none"

  @doc "Every category with resume thresholds."
  @spec categories() :: [String.t()]
  def categories, do: Map.keys(fetch("resume_thresholds"))

  @doc "The heartbeat a reporting session keeps, in milliseconds."
  @spec reporting_interval_ms() :: pos_integer()
  def reporting_interval_ms, do: fetch("reporting_interval_ms")

  @doc "How far a resume may move a position backwards, in the medium's unit."
  @spec backwards_threshold(String.t() | atom()) :: number()
  def backwards_threshold(unit),
    do: Map.fetch!(fetch("backwards_threshold"), to_string(unit))

  @doc "How long a shared surface waits with no input, in milliseconds."
  @spec inactivity_period_ms() :: pos_integer()
  def inactivity_period_ms, do: fetch("inactivity_period_ms")

  @doc "How long the end-of-item offer stands, in milliseconds."
  @spec next_member_offer_ms() :: pos_integer()
  def next_member_offer_ms, do: fetch("next_member_offer_ms")

  @doc "How long after a recording ends a player is still taken to be playing it."
  @spec session_silence_ms() :: pos_integer()
  def session_silence_ms, do: fetch("session_silence_ms")

  @doc "How much of a recording counts as a play: a proportion or a length."
  @spec counts_as_a_play() :: map()
  def counts_as_a_play, do: fetch("counts_as_a_play")

  defp fetch(key), do: Map.fetch!(registry(), key)

  defp registry, do: Registry.read(@source)
end
