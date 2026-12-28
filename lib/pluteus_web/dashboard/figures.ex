defmodule PluteusWeb.Dashboard.Figures do
  @moduledoc "How the developer dashboard says times, kinds and names, and orders its rows."

  @kinds %{request: "Request", page: "Page", job: "Job", other: "Other"}

  @doc "A time in microseconds, in milliseconds or seconds."
  @spec time(non_neg_integer() | nil) :: String.t()
  def time(nil), do: "–"
  def time(taken) when taken < 10_000, do: "#{Float.round(taken / 1_000, 1)} ms"
  def time(taken) when taken < 1_000_000, do: "#{round(taken / 1_000)} ms"
  def time(taken), do: "#{Float.round(taken / 1_000_000, 1)} s"

  @doc "A count, or a dash where there is none to state."
  @spec count(non_neg_integer() | nil) :: String.t()
  def count(nil), do: "–"
  def count(count), do: PluteusWeb.Words.figures(count)

  @doc "What a kind of work is called."
  @spec kind(PluteusWeb.Performance.key()) :: String.t()
  def kind({kind, _name}), do: Map.fetch!(@kinds, kind)

  @doc "A kind of work as a link carries it."
  @spec to_param(PluteusWeb.Performance.key()) :: String.t()
  def to_param({kind, name}), do: "#{kind}:#{name}"

  @doc "The rows a table asks for, and how many there are in all."
  @spec chosen([map()], map(), (map() -> String.t())) :: {[map()], non_neg_integer()}
  def chosen(rows, %{search: search, sort_by: by, sort_dir: direction, limit: limit}, text) do
    found = Enum.filter(rows, &(search == nil or matches?(text.(&1), search)))
    {stated, unstated} = Enum.split_with(found, &(&1[by] != nil))

    {Enum.take(Enum.sort_by(stated, & &1[by], direction) ++ unstated, limit), length(found)}
  end

  defp matches?(text, search),
    do: String.contains?(String.downcase(text), String.downcase(search))
end
