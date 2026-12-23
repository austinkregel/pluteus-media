defmodule PluteusWeb.FindingFacts do
  @moduledoc "What a finding records about its cause, each as a label and a readable value."

  alias Pluteus.Formats
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Registry
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @source "findings"

  @typedoc "One thing a finding records about its cause, as a label and a value."
  @type fact :: {String.t(), String.t()}

  @doc "The facts a finding records, in the registry's order, raising on a key it does not list."
  @spec facts(Finding.t()) :: [fact()]
  def facts(%Finding{kind: kind, detail: detail}) do
    _said = FindingWords.kind!(kind)
    detail = Map.new(detail, fn {key, value} -> {to_string(key), value} end)
    entries = Map.fetch!(registry(), "detail")
    listed = Enum.flat_map(entries, &Map.fetch!(&1, "keys"))

    case Map.keys(detail) -- listed do
      [] ->
        :ok

      unlisted ->
        raise ArgumentError,
              "a #{kind} finding records #{Enum.join(Enum.sort(unlisted), ", ")}, which the " <>
                "findings registry does not list"
    end

    for entry <- entries,
        Map.get(entry, "shown", true),
        present = detail |> Map.take(Map.fetch!(entry, "keys")) |> Map.reject(&nil_value?/1),
        present != %{},
        said <- fact(Map.get(entry, "as"), Map.fetch!(entry, "label"), present, detail),
        do: said
  end

  defp nil_value?({_key, value}), do: is_nil(value)

  defp fact(nil, label, present, _detail), do: [{label, plain(only(present))}]

  defp fact("output", label, present, _detail) do
    case present |> only() |> String.trim() do
      "" -> []
      output -> [{label, output}]
    end
  end

  defp fact("exception", label, present, _detail),
    do: [{label, present |> only() |> banner()}]

  defp fact("milliseconds", label, present, _detail),
    do: [{label, "#{figures(div(only(present), 1000))} s"}]

  defp fact("seconds", label, present, _detail), do: [{label, seconds(only(present))}]
  defp fact("bytes", label, present, _detail), do: [{label, bytes(only(present))}]

  defp fact("pronom", label, present, detail),
    do: [{label, pronom(only(present), detail["bytes"])}]

  defp fact("forensics", _label, %{"bytes" => bytes}, detail) when is_map(bytes),
    do: forensics(bytes, Map.has_key?(detail, "format"))

  defp fact("forensics", label, present, _detail), do: [{label, bytes(only(present))}]

  defp fact("plays", label, %{"decoded_ms" => plays, "stated_ms" => stated}, _detail),
    do: [{label, "#{Medium.clock(plays)} of #{Medium.clock(stated)}"}]

  defp fact("plays", label, %{"decoded_ms" => plays}, _detail),
    do: [{label, Medium.clock(plays)}]

  defp fact("sound", label, %{"sound_ms" => length, "sound_from" => from}, _detail),
    do: [{label, "#{Medium.clock(length)}, after the first #{bytes(from)}"}]

  defp fact("page", label, present, _detail), do: [{label, figures(only(present) + 1)}]

  defp fact("scheme", label, present, _detail),
    do: [{label, registry() |> Map.fetch!("schemes") |> Map.fetch!(only(present))}]

  defp fact("episode", label, %{"season" => 0, "episode" => episode}, _detail),
    do: [{label, "Special #{episode}"}]

  defp fact("episode", label, %{"season" => season, "episode" => episode}, _detail),
    do: [{label, "Season #{season}, episode #{episode}"}]

  defp fact("date", label, present, _detail), do: [{label, Words.date(only(present))}]

  defp only(present) do
    [value] = Map.values(present)
    value
  end

  defp banner(exception) do
    exception
    |> String.replace_prefix("** ", "")
    |> String.split(~r/\n {4}\(/, parts: 2)
    |> hd()
    |> String.trim()
  end

  defp plain(value) when is_binary(value), do: value
  defp plain(value) when is_integer(value), do: figures(value)
  defp plain(value) when is_atom(value) and not is_nil(value), do: Atom.to_string(value)
  defp plain(value) when is_list(value), do: Enum.map_join(value, ", ", &plain/1)

  defp figures(count) when count < 0, do: "-" <> Words.figures(-count)
  defp figures(count), do: Words.figures(count)

  defp bytes(1), do: "1 byte"
  defp bytes(count), do: "#{figures(count)} bytes"

  defp seconds(seconds) when rem(seconds, 3600) == 0, do: "#{figures(div(seconds, 3600))} h"
  defp seconds(seconds) when rem(seconds, 60) == 0, do: "#{figures(div(seconds, 60))} min"
  defp seconds(seconds), do: "#{figures(seconds)} s"

  defp pronom(id, bytes) do
    cond do
      id == Formats.unknown() -> "Unrecognized format"
      is_map(bytes) and is_binary(bytes["format"]) -> "#{bytes["format"]} (#{id})"
      true -> id
    end
  end

  defp forensics(%{"size" => 0}, _named), do: [{"Size", "Empty"}]

  defp forensics(%{"size" => size, "empty" => empty} = bytes, named) do
    contents = if named, do: [], else: [{"Contents", bytes["format"] || "Unrecognized format"}]

    empty_stretches =
      if empty > 0,
        do: [{"Empty", "#{bytes(empty)} (#{share(empty, size)}) in runs of zeros"}],
        else: []

    contents ++
      [{"Size", bytes(size)}] ++
      empty_stretches ++
      [{"Data", data_extent(bytes)}, {"First bytes", spaced(bytes["begins"])}]
  end

  defp data_extent(%{"data_from" => nil}), do: "None · every byte zero"

  defp data_extent(%{"data_from" => 0, "data_to" => size, "size" => size}),
    do: "From start to end"

  defp data_extent(%{"data_from" => from, "data_to" => size, "size" => size}),
    do: "After #{zeros(from)}, to the end"

  defp data_extent(%{"data_from" => 0, "data_to" => to, "size" => size}),
    do: "From the start, with #{zeros(size - to)} at the end"

  defp data_extent(%{"data_from" => from, "data_to" => to, "size" => size}),
    do: "After #{zeros(from)}, with #{zeros(size - to)} at the end"

  defp zeros(1), do: "1 zero byte"
  defp zeros(count), do: "#{figures(count)} zero bytes"

  defp share(part, whole) do
    case round(100 * part / whole) do
      0 -> "under 1%"
      100 when part < whole -> "over 99%"
      percent -> "#{percent}%"
    end
  end

  defp spaced(hex), do: String.replace(hex, ~r/..(?=.)/, "\\0 ")

  defp registry, do: Registry.read(@source)
end
