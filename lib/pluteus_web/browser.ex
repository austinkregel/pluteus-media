defmodule PluteusWeb.Browser do
  @moduledoc "A browser's name, its operating system and its refusals to play, in words."

  alias Pluteus.Registry

  @source "browsers"

  @doc "The browser named by a brand hint or a user agent."
  @spec name(String.t() | nil, String.t() | nil) :: String.t()
  def name(brands, user_agent) do
    hinted(brands) || stated(user_agent, "user_agent_browsers") || "Unknown browser"
  end

  @doc "The operating system named by a platform hint or a user agent, if one is listed."
  @spec system(String.t() | nil, String.t() | nil) :: String.t() | nil
  def system(platform, user_agent) do
    platformed(platform) || stated(user_agent, "user_agent_systems")
  end

  @doc "A media element's refusal to play, in words."
  @spec refused(String.t() | nil, String.t()) :: String.t()
  def refused(cause, why) do
    case Map.fetch(fetch("play_refusals"), cause) do
      {:ok, words} -> words
      :error -> "Not started · #{why}"
    end
  end

  defp hinted(nil), do: nil

  defp hinted(brands) do
    first("client_hint_brands", "brand", &String.contains?(brands, ~s|"#{&1}"|))
  end

  defp platformed(nil), do: nil

  defp platformed(platform),
    do: Map.get(fetch("client_hint_platforms"), String.trim(platform, "\""))

  defp stated(nil, _list), do: nil
  defp stated(user_agent, list), do: first(list, "token", &String.contains?(user_agent, &1))

  defp first(list, key, matches?) do
    list
    |> fetch()
    |> Enum.find_value(fn listed ->
      if matches?.(Map.fetch!(listed, key)), do: Map.fetch!(listed, "name")
    end)
  end

  defp fetch(key), do: Map.fetch!(Registry.read(@source), key)
end
