defmodule Pluteus.Ingest.FindingWords do
  @moduledoc "What each kind of finding is said as."

  alias Pluteus.Formats
  alias Pluteus.Ingest.Finding
  alias Pluteus.Registry
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @source "findings"

  @unknown_posix "unknown POSIX error"

  @typedoc "A finding as the surface says it."
  @type words :: %{
          title: String.t(),
          step: String.t(),
          attempted: String.t() | nil,
          happened: String.t(),
          remedy: String.t() | nil
        }

  @typedoc "One thing a finding records about its cause, as a label and a value."
  @type fact :: {String.t(), String.t()}

  @doc "How a finding is said."
  @spec of(Finding.t()) :: words()
  def of(%Finding{kind: kind, stage: stage}) do
    said = kind!(kind)

    %{
      title: Map.fetch!(said, "title"),
      step: step(stage),
      attempted: Map.get(said, "attempted"),
      happened: said |> Map.fetch!("happened") |> at_stage(kind, stage, "what happened"),
      remedy: remedy(said, kind, stage)
    }
  end

  @doc "The step of the pipeline a stage is said as."
  @spec step(atom()) :: String.t()
  def step(stage), do: registry() |> Map.fetch!("stages") |> Map.fetch!(Atom.to_string(stage))

  @doc "What a finding records about its cause, each as a label and a readable value."
  @spec facts(Finding.t()) :: [fact()]
  def facts(%Finding{kind: kind, detail: detail}) do
    _said = kind!(kind)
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

    facts_of(entries, detail, :recorded)
  end

  @doc "A tool's refusal or a file error as the readable detail a finding records."
  @spec cause(term()) :: %{String.t() => term()}
  def cause({:ffprobe, status, output}) when is_integer(status) and is_binary(output),
    do: %{"tool" => "ffprobe", "status" => status, "output" => output}

  def cause({:siegfried, status, output}) when is_integer(status) and is_binary(output),
    do: %{"tool" => "sf", "status" => status, "output" => output}

  def cause({:siegfried, errors}) when is_binary(errors),
    do: %{"tool" => "sf", "output" => errors}

  def cause({:unreadable, status, output}) when is_integer(status) and is_binary(output),
    do: %{"tool" => "bsdtar", "status" => status, "output" => output}

  def cause({:unreadable, entry, refusal}) when is_binary(entry),
    do: Map.put(cause(refusal), "entry", entry)

  def cause({:document_unreadable, entry, refusal}) when is_binary(entry),
    do: Map.put(cause(refusal), "entry", entry)

  def cause({:timed_out, milliseconds}) when is_integer(milliseconds),
    do: %{"timed_out_after_ms" => milliseconds}

  def cause({:too_long, limit}) when is_integer(limit), do: %{"larger_than" => limit}
  def cause({:too_many, ceiling}) when is_integer(ceiling), do: %{"more_entries_than" => ceiling}

  def cause({:ffmpeg, status}) when is_integer(status),
    do: %{"tool" => "ffmpeg", "status" => status}

  def cause(:no_samples_decoded), do: %{"samples" => 0}

  def cause(%{"detail" => %{} = said}),
    do: %{"output" => said |> Map.values() |> Enum.map_join("\n", &said/1)}

  def cause(%{"detail" => said}) when is_binary(said), do: %{"output" => said}

  def cause({:status, status}) when is_integer(status), do: %{"http_status" => status}
  def cause({:transport, reason}), do: cause(reason)

  def cause({:short, [expected: expected, got: got]}),
    do: %{"expected_bytes" => expected, "got_bytes" => got}

  def cause({file, stopped}) when is_binary(file), do: Map.put(cause(stopped), "file", file)

  def cause({:unexpected, status, body}) when is_integer(status), do: cause({status, body})

  def cause({status, %{"detail" => _said} = body}) when is_integer(status),
    do: Map.put(cause(body), "http_status", status)

  def cause({status, body}) when is_integer(status),
    do: %{"http_status" => status, "output" => said(body)}

  def cause({:names_outside_itself, named}) when is_list(named),
    do: %{"names_outside" => named}

  def cause({:fatal_error, {_location, _entity, line}, reason, _end_tags, _state})
      when is_integer(line),
      do: %{"line" => line, "error" => said(reason)}

  def cause({:unparseable, said}) when is_binary(said) do
    case literal(said) do
      {:ok, decoded} when not is_binary(decoded) -> cause(decoded)
      _undecoded -> %{"error" => said}
    end
  end

  def cause(error) when is_atom(error) do
    case posix(error) do
      {:ok, message} -> %{"error" => message}
      :error -> %{"refusal" => said(error)}
    end
  end

  def cause(refusal), do: %{"refusal" => said(refusal)}

  @doc "Every kind the registry says."
  @spec kinds() :: [String.t()]
  def kinds, do: registry() |> Map.fetch!("of_kind") |> Map.keys() |> Enum.sort()

  defp remedy(said, kind, stage) do
    case Map.fetch(said, "remedy") do
      {:ok, remedy} -> remedy |> at_stage(kind, stage, "what may be done") |> remedy!()
      :error -> nil
    end
  end

  defp at_stage(said, _kind, _stage, _part) when is_binary(said), do: said

  defp at_stage(by_stage, kind, stage, part) when is_map(by_stage) do
    case Map.fetch(by_stage, Atom.to_string(stage)) do
      {:ok, said} ->
        said

      :error ->
        raise ArgumentError,
              "the findings registry says #{part} of #{kind} at " <>
                "#{Enum.join(Map.keys(by_stage), ", ")}, and it was recorded at #{stage}"
    end
  end

  defp facts_of(entries, detail, read) do
    for entry <- entries,
        Map.get(entry, "shown", true),
        present = detail |> Map.take(Map.fetch!(entry, "keys")) |> Map.reject(&nil_value?/1),
        present != %{},
        said <- fact(Map.get(entry, "as"), Map.fetch!(entry, "label"), present, detail, read),
        do: said
  end

  defp nil_value?({_key, value}), do: is_nil(value)

  defp fact(nil, label, present, _detail, _read), do: [{label, plain(only(present))}]

  defp fact("output", label, present, _detail, _read) do
    case present |> only() |> String.trim() do
      "" -> []
      output -> [{label, output}]
    end
  end

  defp fact("exception", label, present, _detail, _read),
    do: [{label, present |> only() |> banner()}]

  defp fact("term", label, present, _detail, :recorded), do: termed(label, only(present))
  defp fact("term", label, present, _detail, :decoded), do: [{label, plain(only(present))}]

  defp fact("milliseconds", label, present, _detail, _read),
    do: [{label, "#{figures(div(only(present), 1000))} s"}]

  defp fact("seconds", label, present, _detail, _read), do: [{label, seconds(only(present))}]
  defp fact("bytes", label, present, _detail, _read), do: [{label, bytes(only(present))}]

  defp fact("pronom", label, present, detail, _read),
    do: [{label, pronom(only(present), detail["bytes"])}]

  defp fact("forensics", _label, %{"bytes" => bytes}, detail, _read) when is_map(bytes),
    do: forensics(bytes, Map.has_key?(detail, "format"))

  defp fact("forensics", label, present, _detail, _read), do: [{label, bytes(only(present))}]

  defp fact("plays", label, %{"decoded_ms" => plays, "stated_ms" => stated}, _detail, _read),
    do: [{label, "#{Medium.clock(plays)} of #{Medium.clock(stated)}"}]

  defp fact("plays", label, %{"decoded_ms" => plays}, _detail, _read),
    do: [{label, Medium.clock(plays)}]

  defp fact("sound", label, %{"sound_ms" => length, "sound_from" => from}, _detail, _read),
    do: [{label, "#{Medium.clock(length)}, after the first #{bytes(from)}"}]

  defp fact("page", label, present, _detail, _read), do: [{label, figures(only(present) + 1)}]

  defp fact("scheme", label, present, _detail, _read),
    do: [{label, registry() |> Map.fetch!("schemes") |> Map.fetch!(only(present))}]

  defp fact("episode", label, %{"season" => 0, "episode" => episode}, _detail, _read),
    do: [{label, "Special #{episode}"}]

  defp fact("episode", label, %{"season" => season, "episode" => episode}, _detail, _read),
    do: [{label, "Season #{season}, episode #{episode}"}]

  defp fact("date", label, present, _detail, _read), do: [{label, Words.date(only(present))}]

  defp only(present) do
    [value] = Map.values(present)
    value
  end

  defp termed(label, said) when is_binary(said) do
    case literal(said) do
      {:ok, decoded} when is_binary(decoded) -> [{label, banner(decoded)}]
      {:ok, decoded} -> facts_of(Map.fetch!(registry(), "detail"), cause(decoded), :decoded)
      :error -> [{label, said}]
    end
  end

  defp termed(label, value), do: [{label, plain(value)}]

  defp literal(said) do
    case Code.string_to_quoted(said, existing_atoms_only: true) do
      {:ok, quoted} -> unquoted(quoted)
      {:error, _not_elixir} -> :error
    end
  end

  defp unquoted(value) when is_atom(value) or is_number(value) or is_binary(value),
    do: {:ok, value}

  defp unquoted({:-, _meta, [number]}) when is_number(number), do: {:ok, -number}

  defp unquoted({:sigil_c, _meta, [{:<<>>, _parts, [chars]}, []]}) when is_binary(chars),
    do: {:ok, chars |> Macro.unescape_string() |> String.to_charlist()}

  defp unquoted({:{}, _meta, elements}) do
    with {:ok, list} <- all(elements), do: {:ok, List.to_tuple(list)}
  end

  defp unquoted({:%{}, _meta, pairs}) do
    with {:ok, list} <- all(pairs), do: {:ok, Map.new(list)}
  end

  defp unquoted({first, second}) do
    with {:ok, [first, second]} <- all([first, second]), do: {:ok, {first, second}}
  end

  defp unquoted(list) when is_list(list), do: all(list)
  defp unquoted(_call), do: :error

  defp all(quoted) do
    Enum.reduce_while(quoted, {:ok, []}, fn element, {:ok, done} ->
      case unquoted(element) do
        {:ok, value} -> {:cont, {:ok, done ++ [value]}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp banner(exception) do
    exception
    |> String.replace_prefix("** ", "")
    |> String.split(~r/\n {4}\(/, parts: 2)
    |> hd()
    |> String.trim()
  end

  defp posix(error) do
    message = error |> :file.format_error() |> to_string()

    if String.starts_with?(message, @unknown_posix), do: :error, else: {:ok, message}
  end

  defp said(value) when is_binary(value), do: value
  defp said(value) when is_integer(value), do: figures(value)
  defp said(nil), do: "none"

  defp said(value) when is_atom(value) do
    case posix(value) do
      {:ok, message} -> message
      :error -> value |> Atom.to_string() |> String.replace("_", " ")
    end
  end

  defp said(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.map_join(" · ", &said/1)

  defp said(value) when is_list(value) do
    if value != [] and List.ascii_printable?(value),
      do: List.to_string(value),
      else: Enum.map_join(value, ", ", &said/1)
  end

  defp said(value) when is_map(value),
    do: Enum.map_join(value, ", ", fn {key, held} -> "#{said(key)} #{said(held)}" end)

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

  defp kind!(kind) do
    case Map.fetch(Map.fetch!(registry(), "of_kind"), kind) do
      {:ok, said} ->
        said

      :error ->
        raise ArgumentError,
              "#{inspect(kind)} is a kind of finding the findings registry does not say"
    end
  end

  defp remedy!(name), do: registry() |> Map.fetch!("remedies") |> Map.fetch!(name)

  defp registry, do: Registry.read(@source)
end
