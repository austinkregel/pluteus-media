defmodule Pluteus.Ingest.FindingWords do
  @moduledoc "What each kind of finding is said as, and the fields a finding records of its cause."

  alias Pluteus.Ingest.Finding
  alias Pluteus.Registry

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

  def cause({:unparseable, line, reason}) when is_integer(line),
    do: %{"line" => line, "error" => said(reason)}

  def cause({:malformed, part}) when is_atom(part), do: %{"malformed_part" => part!(part)}
  def cause({:truncated, part}) when is_atom(part), do: %{"truncated_part" => part!(part)}

  def cause({:unsupported_version, version}) when is_integer(version),
    do: %{"unsupported_version" => version}

  def cause({:unsupported, what}) when is_binary(what), do: %{"unsupported" => what}
  def cause({:not_announced, header}) when is_binary(header), do: %{"not_announced" => header}

  def cause({:failed_connect, [{:to_address, {host, port}}, {_family, _families, reason}]}),
    do: Map.put(cause(reason), "host", "#{host}:#{port}")

  def cause({:tls_alert, {_alert, description}}), do: %{"error" => said(description)}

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

  @doc "How the registry says a kind, raising for a kind it does not say."
  @spec kind!(String.t()) :: map()
  def kind!(kind) do
    case Map.fetch(Map.fetch!(registry(), "of_kind"), kind) do
      {:ok, said} ->
        said

      :error ->
        raise ArgumentError,
              "#{inspect(kind)} is a kind of finding the findings registry does not say"
    end
  end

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

  defp posix(error) do
    message = error |> :file.format_error() |> to_string()

    if String.starts_with?(message, @unknown_posix), do: :error, else: {:ok, message}
  end

  defp said(value) when is_binary(value), do: value
  defp said(value) when is_integer(value), do: Integer.to_string(value)
  defp said(nil), do: "none"

  defp said(value) when is_atom(value) do
    case posix(value) do
      {:ok, message} -> message
      :error -> registry() |> Map.fetch!("refusals") |> Map.fetch!(Atom.to_string(value))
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

  defp part!(part) do
    named = Atom.to_string(part)
    _name = registry() |> Map.fetch!("tag_parts") |> Map.fetch!(named)
    named
  end

  defp remedy!(name), do: registry() |> Map.fetch!("remedies") |> Map.fetch!(name)

  defp registry, do: Registry.read(@source)
end
