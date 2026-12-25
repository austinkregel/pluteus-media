defmodule Pluteus.Library.ReadingHours do
  @moduledoc "The hours in which whole files are read from the library roots, and how much is queued at a time."

  @type hours :: {Time.t(), Time.t()}

  @doc "When reading starts and stops each day, in the deployment's own time zone."
  @spec hours() :: hours()
  def hours, do: {config(:from), config(:until)}

  @doc "Whether whole files are read at a local time of day. Equal hours never close."
  @spec open?(Time.t()) :: boolean()
  def open?(now \\ Time.from_erl!(elem(:calendar.local_time(), 1))) do
    {from, until} = hours()

    case Time.compare(from, until) do
      :eq -> true
      :lt -> not before?(now, from) and before?(now, until)
      :gt -> not before?(now, from) or before?(now, until)
    end
  end

  @doc "The deployment's offset from UTC, in minutes."
  @spec utc_offset_minutes() :: integer()
  def utc_offset_minutes do
    utc = :calendar.universal_time()
    local = :calendar.universal_time_to_local_time(utc)

    div(
      :calendar.datetime_to_gregorian_seconds(local) -
        :calendar.datetime_to_gregorian_seconds(utc),
      60
    )
  end

  @doc "The files to queue next for one kind of reading, in the order given, beside the bytes already waiting."
  @spec next([item], :verification_bytes | :analysis_bytes, non_neg_integer(), (item ->
                                                                                  non_neg_integer())) ::
          [item]
        when item: term()
  def next(items, kind, waiting_bytes, size_of) do
    items
    |> Enum.reduce_while({[], config(kind) - waiting_bytes}, fn item, {taken, room} ->
      if room > 0,
        do: {:cont, {[item | taken], room - size_of.(item)}},
        else: {:halt, {taken, room}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp before?(a, b), do: Time.compare(a, b) == :lt

  defp config(key), do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
