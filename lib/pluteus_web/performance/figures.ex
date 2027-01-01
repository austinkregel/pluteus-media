defmodule PluteusWeb.Performance.Figures do
  @moduledoc "How the performance pages say times, shares, moments, places in the code, and the names of work."

  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Chrome
  alias PluteusWeb.Native
  alias PluteusWeb.Performance
  alias PluteusWeb.Words

  @second 1_000_000
  @minute 60 * @second
  @hour 60 * @minute

  @kinds %{
    page: "Page",
    request: "Request",
    app: "Music app",
    job: "Job",
    background: "Outside any page or job"
  }

  @steps %{
    request: "Request",
    mount: "Mount",
    patch: "Patch",
    render: "Render",
    message: "Message",
    job: "Job",
    other: "Other"
  }

  @pages %{
    "/settings" => "Settings",
    "/settings/jobs/:name" => "Settings · one job",
    "/settings/performance" => "Performance",
    "/settings/performance/work" => "Performance · one page or job",
    "/settings/performance/query/:id" => "Performance · one query",
    "/findings" => "Findings",
    "/findings/set-aside" => "Findings · set aside",
    "/findings/cleared" => "Findings · cleared",
    "/findings/kinds/:kind" => "Findings · one kind",
    "/findings/recordings" => "Findings · damaged recordings",
    "/findings/copies/:key" => "Findings · one place",
    "/findings/pairs/:id" => "Findings · one pair",
    "/search" => "Search",
    "/notices" => "Notices",
    "/account" => "Account",
    "TransportLive" => "Player bar"
  }

  @doc "A time in microseconds, in the two largest units that say it, or a dash where there is none."
  @spec time(number() | nil) :: String.t()
  def time(nil), do: "–"
  def time(took) when took == 0, do: "0 ms"
  def time(took) when took < 50, do: "<0.1 ms"
  def time(took) when took < 9_950, do: "#{Float.round(took / 1_000, 1)} ms"
  def time(took) when took < 999_500, do: "#{round(took / 1_000)} ms"
  def time(took) when took < 59.95 * @second, do: "#{Float.round(took / @second, 1)} s"

  def time(took) when took < @hour - @second / 2 do
    seconds = round(took / @second)
    paired(div(seconds, 60), "min", rem(seconds, 60), "s")
  end

  def time(took) do
    minutes = round(took / @minute)
    paired(div(minutes, 60), "h", rem(minutes, 60), "min")
  end

  defp paired(large, unit, 0, _smaller), do: "#{large} #{unit}"
  defp paired(large, unit, small, smaller), do: "#{large} #{unit} #{small} #{smaller}"

  @doc "A time in microseconds as short as an axis needs it."
  @spec tick(number()) :: String.t()
  def tick(took) when took == 0, do: "0"
  def tick(took) when took < 999_500, do: "#{short(took / 1_000)} ms"
  def tick(took) when took < 59.5 * @second, do: "#{short(took / @second)} s"
  def tick(took) when took < @hour, do: "#{short(took / @minute)} min"
  def tick(took), do: "#{short(took / @hour)} h"

  defp short(number) when number >= 9.95, do: "#{round(number)}"

  defp short(number) do
    rounded = Float.round(number / 1, 1)
    if rounded == trunc(rounded), do: "#{trunc(rounded)}", else: "#{rounded}"
  end

  @doc "A count, or a dash where there is none."
  @spec count(non_neg_integer() | nil) :: String.t()
  def count(nil), do: "–"
  def count(count), do: Words.figures(count)

  @doc "A count and what it counts."
  @spec counted(non_neg_integer(), String.t(), String.t()) :: String.t()
  def counted(1, one, _several), do: "1 #{one}"
  def counted(count, _one, several), do: "#{Words.figures(count)} #{several}"

  @doc "A part of a whole in per cent."
  @spec share(number(), number()) :: String.t()
  def share(_part, whole) when whole == 0, do: "0%"

  def share(part, whole) do
    case round(part / whole * 100) do
      0 when part > 0 -> "<1%"
      share -> "#{share}%"
    end
  end

  @doc "A part of a whole as the width of a bar."
  @spec width(number(), number()) :: String.t()
  def width(_part, whole) when whole == 0, do: "width: 0%"
  def width(part, whole), do: "width: #{Float.round(min(part / whole, 1.0) * 100, 2)}%"

  @doc "A moment in milliseconds as this server's clock reads it."
  @spec local(integer()) :: NaiveDateTime.t()
  def local(moment) do
    moment
    |> :calendar.system_time_to_local_time(:millisecond)
    |> NaiveDateTime.from_erl!()
  end

  @doc "A moment as its day and time."
  @spec moment(integer()) :: String.t()
  def moment(moment) do
    at = local(moment)
    "#{at.day} #{Calendar.strftime(at, "%B, %H:%M")}"
  end

  @doc "A moment as its time, with its day where that is another."
  @spec clock(integer(), integer()) :: String.t()
  def clock(moment, now) do
    at = local(moment)

    if NaiveDateTime.to_date(at) == NaiveDateTime.to_date(local(now)),
      do: Calendar.strftime(at, "%H:%M"),
      else: moment(moment)
  end

  @doc "How long passed between two moments, in its largest unit."
  @spec elapsed(integer(), integer()) :: String.t()
  def elapsed(from, until) do
    minutes = div(max(until - from, 0), 60_000)

    cond do
      minutes < 1 -> "under a minute"
      minutes < 60 -> "#{minutes} min"
      minutes < 48 * 60 -> "#{div(minutes, 60)} h"
      true -> "#{div(minutes, 24 * 60)} days"
    end
  end

  @doc "What a kind of work is."
  @spec kind(Performance.kind()) :: String.t()
  def kind(kind), do: Map.fetch!(@kinds, kind)

  @doc "What a step of a page is called."
  @spec step(Performance.step()) :: String.t()
  def step({:event, event}), do: event
  def step(step), do: Map.fetch!(@steps, step)

  @doc "What a kind of work is called: a page by the name it carries in the interface."
  @spec name(Performance.work_key()) :: String.t()
  def name({:page, page}), do: Map.get(pages(), page, page)
  def name({_kind, name}), do: name

  defp pages do
    modes = for {mode, at} <- Chrome.addressed(), into: %{}, do: {at, Chrome.rail_noun(mode)}

    entities =
      for {kind, path} <- Native.paths(), into: %{} do
        {"/#{path}/:id",
         kind |> Atom.to_string() |> String.replace("_", " ") |> Words.capitalized()}
      end

    surfaces =
      for surface <- Surfaces.surfaces(), into: %{} do
        {"/works/:id/#{surface}", "Work · #{surface}"}
      end

    @pages |> Map.merge(entities) |> Map.merge(surfaces) |> Map.merge(modes)
  end

  @doc "A kind of work as an address carries it."
  @spec to_param(Performance.work_key()) :: String.t()
  def to_param({kind, name}), do: "#{kind}:#{name}"

  @doc "The kind of work an address carries."
  @spec from_param(String.t()) :: {:ok, Performance.work_key()} | :error
  def from_param(param) do
    with [kind, name] <- String.split(param, ":", parts: 2),
         kind when kind != nil <- Enum.find(Map.keys(@kinds), &(Atom.to_string(&1) == kind)) do
      {:ok, {kind, name}}
    else
      _unknown -> :error
    end
  end

  @doc "The line of code a query runs from."
  @spec place(String.t() | nil) :: String.t()
  def place(nil), do: "Outside Pluteus"
  def place(at), do: String.replace_prefix(at, "lib/", "")

  @doc "The line of code a query runs from, short of the folder every one is in."
  @spec short_place(String.t() | nil) :: String.t()
  def short_place(at), do: at |> place() |> String.replace_prefix("pluteus/", "")
end
