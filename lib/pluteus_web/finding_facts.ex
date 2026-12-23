defmodule PluteusWeb.FindingFacts do
  @moduledoc "What a finding records about its cause, each as a label and a readable value."

  alias Pluteus.Catalog
  alias Pluteus.Formats
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Registry
  alias Pluteus.Serials
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @source "findings"

  @typedoc "One thing a finding records about its cause, as a label and a value."
  @type fact :: {String.t(), String.t()}

  @doc "The facts a finding records, in the registry's order, raising on a key it does not list."
  @spec facts(Finding.t()) :: [fact()]
  def facts(%Finding{} = finding), do: said(finding, strides([finding]))

  @doc "The facts each of many findings records, keyed by finding, with what they name read together."
  @spec facts_of_many([Finding.t()]) :: %{Ecto.UUID.t() => [fact()]}
  def facts_of_many(findings) do
    strides = strides(findings)
    Map.new(findings, &{&1.id, said(&1, strides)})
  end

  @doc "The label the findings registry gives a detail key."
  @spec label!(String.t()) :: String.t()
  def label!(key) do
    case Enum.find(Map.fetch!(registry(), "detail"), &(key in Map.fetch!(&1, "keys"))) do
      nil -> raise ArgumentError, "the findings registry lists no #{key}"
      entry -> Map.fetch!(entry, "label")
    end
  end

  defp said(%Finding{kind: kind, detail: detail}, strides) do
    _said = FindingWords.kind!(kind)
    detail = stringed(detail)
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
        said <- fact(Map.get(entry, "as"), Map.fetch!(entry, "label"), present, detail, strides),
        do: said
  end

  defp stringed(detail), do: Map.new(detail, fn {key, value} -> {to_string(key), value} end)

  defp strides(findings) do
    serials =
      for %Finding{detail: detail} <- findings,
          serial = stringed(detail)["serial_manifestation_id"],
          serial != nil,
          uniq: true,
          do: serial

    works = Catalog.works_of_many(serials)

    Map.new(serials, fn serial ->
      work = Map.fetch!(works, serial)
      {serial, IngestRegistry.season_stride(Catalog.category_of(work, Place.category_scheme()))}
    end)
  end

  defp nil_value?({_key, value}), do: is_nil(value)

  defp fact(nil, label, present, _detail, _strides), do: [{label, plain(only(present))}]

  defp fact("output", label, present, _detail, _strides) do
    case present |> only() |> String.trim() do
      "" -> []
      output -> [{label, output}]
    end
  end

  defp fact("exception", label, present, _detail, _strides),
    do: [{label, present |> only() |> banner()}]

  defp fact("milliseconds", label, present, _detail, _strides),
    do: [{label, "#{figures(div(only(present), 1000))} s"}]

  defp fact("seconds", label, present, _detail, _strides), do: [{label, seconds(only(present))}]
  defp fact("bytes", label, present, _detail, _strides), do: [{label, bytes(only(present))}]

  defp fact("pronom", label, present, detail, _strides),
    do: [{label, pronom(only(present), detail["bytes"])}]

  defp fact("forensics", _label, %{"bytes" => bytes}, detail, _strides) when is_map(bytes),
    do: forensics(bytes, Map.has_key?(detail, "format"))

  defp fact("forensics", label, present, _detail, _strides), do: [{label, bytes(only(present))}]

  defp fact("plays", label, %{"decoded_ms" => plays, "stated_ms" => stated}, _detail, _strides),
    do: [{label, "#{Medium.clock(plays)} of #{Medium.clock(stated)}"}]

  defp fact("plays", label, %{"decoded_ms" => plays}, _detail, _strides),
    do: [{label, Medium.clock(plays)}]

  defp fact("sound", label, %{"sound_ms" => length, "sound_from" => from}, _detail, _strides),
    do: [{label, "#{Medium.clock(length)}, after the first #{bytes(from)}"}]

  defp fact("page", label, present, _detail, _strides), do: [{label, figures(only(present) + 1)}]

  defp fact("scheme", label, present, _detail, _strides),
    do: [{label, named("schemes", only(present))}]

  defp fact("episode", label, %{"season" => season, "episode" => episode}, _detail, _strides),
    do: [{label, episode(season, episode)}]

  defp fact("place", label, %{"position" => position}, detail, strides) do
    stride = Map.fetch!(strides, Map.fetch!(detail, "serial_manifestation_id"))

    case Serials.seasoned(position, stride) do
      {nil, number} -> [{label, figures(number)}]
      {season, episode} -> [{label, episode(season, episode)}]
    end
  end

  defp fact("media_class", label, present, _detail, _strides),
    do: [{label, named("media_classes", to_string(only(present)))}]

  defp fact("imdb_title_type", label, present, _detail, _strides),
    do: [{label, named("imdb_title_types", only(present))}]

  defp fact("tag_part", label, present, _detail, _strides),
    do: [{label, named("tag_parts", only(present))}]

  defp fact("script_part", label, present, _detail, _strides),
    do: [{label, named("script_parts", only(present))}]

  defp fact("date", label, present, _detail, _strides), do: [{label, Words.date(only(present))}]

  defp only(present) do
    [value] = Map.values(present)
    value
  end

  defp named(map, code), do: registry() |> Map.fetch!(map) |> Map.fetch!(code)

  defp episode(0, episode), do: "Special #{episode}"
  defp episode(season, episode), do: "Season #{season}, episode #{episode}"

  defp banner(exception) do
    exception
    |> String.replace_prefix("** ", "")
    |> String.split(~r/\n {4}\(/, parts: 2)
    |> hd()
    |> String.trim()
  end

  defp plain(value) when is_binary(value), do: value
  defp plain(value) when is_integer(value), do: figures(value)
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
      is_map(bytes) and is_binary(bytes["format"]) -> bytes["format"]
      true -> format_name!(id)
    end
  end

  defp format_name!(id) do
    "ingest"
    |> Registry.read()
    |> Map.fetch!("media_types")
    |> Map.fetch!(id)
    |> IngestRegistry.name_of_media_type()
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
