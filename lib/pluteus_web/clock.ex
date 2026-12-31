defmodule PluteusWeb.Clock do
  @moduledoc "Moments, days and schedules in the deployment's own time zone, as Settings says them."

  alias Pluteus.LocalTime

  @doc "A moment as its time, with its day where that is not today."
  @spec at(DateTime.t(), DateTime.t()) :: String.t()
  def at(moment, now) do
    local = LocalTime.of(moment)
    today = now |> LocalTime.of() |> NaiveDateTime.to_date()
    time = Calendar.strftime(local, "%H:%M")

    case NaiveDateTime.to_date(local) do
      ^today -> time
      date -> "#{day(date, today)} #{time}"
    end
  end

  @doc "A date as its day and month, with its year where that is not this one."
  @spec day(Date.t(), Date.t()) :: String.t()
  def day(%Date{year: year} = date, %Date{year: year}), do: Calendar.strftime(date, "%-d %b")
  def day(date, _today), do: Calendar.strftime(date, "%-d %b %Y")

  @doc "How often a cron schedule runs, its hours moved from UTC by an offset in minutes."
  @spec every(String.t(), integer()) :: String.t()
  def every(schedule, offset) do
    case String.split(schedule) do
      ["*", "*", "*", "*", "*"] ->
        "Every minute"

      [minute, "*", "*", "*", "*"] ->
        case Regex.run(~r{\A(?:\*|\d+-59)/(\d+)\z}, minute, capture: :all_but_first) do
          [apart] -> "Every #{apart} min"
          nil -> "Hourly at :#{padded(Integer.mod(String.to_integer(minute) + offset, 60))}"
        end

      [minute, hour, "*", "*", "*"] ->
        of_day =
          Integer.mod(String.to_integer(hour) * 60 + String.to_integer(minute) + offset, 1_440)

        "Daily at #{padded(div(of_day, 60))}:#{padded(rem(of_day, 60))}"
    end
  end

  @doc "The hours of the day something runs between."
  @spec hours(%{:from => Time.t(), :until => Time.t(), optional(atom()) => term()}) :: String.t()
  def hours(%{from: same, until: same}), do: "All day"

  def hours(%{from: from, until: until}),
    do: "#{Calendar.strftime(from, "%H:%M")}–#{Calendar.strftime(until, "%H:%M")}"

  defp padded(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")
end
