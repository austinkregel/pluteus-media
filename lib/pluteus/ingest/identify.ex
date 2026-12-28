defmodule Pluteus.Ingest.Identify do
  @moduledoc "Identifies stored bytes."

  alias Pluteus.Formats
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Container
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Probe
  alias Pluteus.Ingest.Registry
  alias Pluteus.Storage

  @content_types ~w(audio video subtitle)

  @head_bytes 4_096

  @doc "Everything identification records about an acquisition's stored bytes, or why it cannot."
  @spec identify(Acquisition.t()) :: {:ok, map()} | {:error, {String.t(), map()}}
  def identify(%Acquisition{} = acquisition),
    do: identify(acquisition, Storage.path(acquisition.location))

  @doc "The same, of a file read at a path rather than at its location."
  @spec identify(Acquisition.t(), Path.t()) :: {:ok, map()} | {:error, {String.t(), map()}}
  def identify(%Acquisition{} = acquisition, path) do
    file_name = Path.basename(acquisition.inbox_path)

    companion_kind =
      Registry.companion_kind(file_name, fn -> Storage.leading_file(path, @head_bytes) end)

    with {:ok, format} <- format(path),
         :ok <- no_program(path, format, file_name),
         {:ok, probe} <- probe(path, format, companion_kind) do
      streams = streams(probe)

      with {:ok, media_class, container_tags} <-
             media_class(companion_kind, streams, probe, format, path) do
        {:ok,
         %{
           format: format,
           probe: probe,
           streams: streams,
           essence: essence(streams, probe, format),
           media_class: media_class,
           companion_kind: companion_kind,
           container_tags: container_tags
         }}
      end
    end
  end

  defp format(path) do
    case Formats.identify_file(path) do
      {:ok, format} ->
        if format == Formats.unknown(), do: {:ok, by_signature(path)}, else: {:ok, format}

      {:error, reason} ->
        {:error, {"format_unidentifiable", FindingWords.cause(reason)}}
    end
  end

  defp by_signature(path) do
    path
    |> Storage.leading_file(Registry.signature_span())
    |> Registry.byte_signature()
    |> case do
      nil -> Formats.unknown()
      format -> format
    end
  end

  defp no_program(path, format, file_name) do
    program? = Registry.program_format?(format) and binary?(path)

    cond do
      program? and Registry.posed_name?(file_name) -> program("program_under_another_name", path)
      program? or Registry.program_name?(file_name) -> program("program", path)
      true -> :ok
    end
  end

  defp binary?(path), do: path |> Storage.leading_file(@head_bytes) |> String.contains?(<<0>>)

  defp program(kind, path) do
    case Formats.name_file(path) do
      {:ok, nil} -> {:error, {kind, %{}}}
      {:ok, name} -> {:error, {kind, %{"format_name" => name}}}
      {:error, reason} -> {:error, {"format_unidentifiable", FindingWords.cause(reason)}}
    end
  end

  defp probe(path, format, companion_kind) do
    if companion_kind == nil and holds_no_streams?(format),
      do: {:ok, nil},
      else: probed(path, format, companion_kind)
  end

  defp holds_no_streams?(format),
    do: Registry.streamless_format(format) != nil or Registry.archive_format(format) != nil

  defp probed(path, format, companion_kind) do
    case Probe.probe_file(path) do
      {:ok, probe} ->
        {:ok, if(Registry.text_reader?(probe["format"]["format_name"]), do: nil, else: probe)}

      {:error, {:ffprobe, _status, _output}} when companion_kind != nil ->
        {:ok, nil}

      {:error, {:ffprobe, status, output}} ->
        {:error, {"undecodable", %{format: format, status: status, output: output}}}
    end
  end

  @doc "One summary per probed stream."
  @spec streams(map() | nil) :: [map()]
  def streams(nil), do: []

  def streams(%{} = probe) do
    probe
    |> Map.get("streams", [])
    |> Enum.map(fn stream ->
      content = content?(stream)

      %{
        "kind" => stream["codec_type"],
        "codec" => stream["codec_name"],
        "language" => language(stream),
        "disposition" => disposition(stream),
        "channels" => stated_channels(stream["channels"]),
        "channel_layout" => stream["channel_layout"],
        "content" => content,
        "essence" => if(content, do: Atom.to_string(Registry.stream_essence(stream)))
      }
    end)
  end

  defp stated_channels(0), do: nil
  defp stated_channels(channels), do: channels

  defp content?(stream) do
    stream["codec_type"] in @content_types and
      get_in(stream, ["disposition", "attached_pic"]) != 1
  end

  defp language(stream) do
    case get_in(stream, ["tags", "language"]) do
      nil -> nil
      "und" -> nil
      language -> language
    end
  end

  defp disposition(stream) do
    stream
    |> Map.get("disposition", %{})
    |> Enum.filter(fn {_flag, set} -> set == 1 end)
    |> Enum.map(fn {flag, _set} -> flag end)
    |> Enum.sort()
  end

  @doc "The file's essence from its content streams, or from its format where there are none."
  @spec essence([map()], map() | nil, String.t()) :: atom()
  def essence([], _probe, format) do
    case Registry.streamless_format(format) do
      %{essence: essence} -> essence
      nil -> :unknown
    end
  end

  def essence(streams, _probe, _format) do
    essences = for %{"content" => true, "essence" => essence} <- streams, do: essence

    cond do
      essences == [] -> :not_applicable
      "lossy" in essences -> :lossy
      Enum.all?(essences, &(&1 == "lossless")) -> :lossless
      true -> :unknown
    end
  end

  defp media_class(kind, _streams, _probe, _format, _path) when is_binary(kind),
    do: {:ok, :companion, %{}}

  defp media_class(nil, streams, probe, format, path) do
    kinds = for %{"content" => true, "kind" => kind} <- streams, do: kind

    cond do
      "video" in kinds ->
        {:ok,
         if(Registry.image_container?(probe["format"]["format_name"]), do: :image, else: :video),
         %{}}

      "audio" in kinds ->
        {:ok, :audio, %{}}

      "subtitle" in kinds ->
        {:ok, :text, %{}}

      true ->
        streamless_class(streams, format, path)
    end
  end

  defp streamless_class(streams, format, path) do
    case {Registry.streamless_format(format), Registry.archive_format(format)} do
      {%{class: class}, _archive} when streams == [] ->
        {:ok, class, %{}}

      {nil, %{class: class}} when streams == [] ->
        corroborated(class, format, path)

      _unclassified ->
        {:error, {"unclassifiable", %{format: format, streams: length(streams)}}}
    end
  end

  defp corroborated(class, format, path) do
    case Container.read_file(path) do
      {:ok, %{content: [], documents: []}} ->
        {:error, {"archive_is_empty", %{format: format}}}

      {:ok, %{content: [], documents: documents}} ->
        {:error, {"archive_holds_no_content", %{format: format, documents: documents}}}

      {:ok, %{content: content, tags: tags}} ->
        case Enum.reject(content, &Registry.renderable_entry?/1) do
          [] -> {:ok, class, tags}
          unreadable -> {:error, {"unclassifiable", %{format: format, entries: unreadable}}}
        end

      {:error, refusal} ->
        {:error, refused(format, refusal)}
    end
  end

  defp refused(format, {:too_many, _ceiling} = refusal),
    do: {"archive_holds_too_much", of_format(refusal, format)}

  defp refused(format, {:too_long, _limit} = refusal),
    do: {"archive_holds_too_much", of_format(refusal, format)}

  defp refused(format, {:timed_out, _milliseconds} = refusal),
    do: {"archive_unreadable", of_format(refusal, format)}

  defp refused(format, {:unreadable, _status, _output} = refusal),
    do: {"archive_unreadable", of_format(refusal, format)}

  defp refused(format, {:document_unreadable, _entry, _reason} = refusal),
    do: {"container_document_unreadable", of_format(refusal, format)}

  defp of_format(refusal, format), do: Map.put(FindingWords.cause(refusal), "format", format)
end
