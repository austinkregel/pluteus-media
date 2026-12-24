defmodule Pluteus.Ingest.Streams do
  @moduledoc "Reading placement evidence out of probe output."

  alias Pluteus.Ingest.Registry

  @key {__MODULE__, :ffprobe_version}

  @unstable_dispositions ["default"]

  @doc "A file's embedded tags that state a value, with keys lowercased and in Unicode normal form C."
  @spec tags(map() | nil) :: map()
  def tags(nil), do: %{}

  def tags(%{"format" => %{"format_name" => format_name} = format} = probe) do
    format_name
    |> Registry.tags_on_stream?()
    |> stream_tags(probe)
    |> valued()
    |> Map.merge(valued(format["tags"] || %{}))
    |> Map.new(fn {key, value} ->
      {key |> String.downcase() |> String.normalize(:nfc), String.normalize(value, :nfc)}
    end)
  end

  defp valued(tags), do: Map.reject(tags, fn {_key, value} -> String.trim(value) == "" end)

  defp stream_tags(false, _probe), do: %{}

  defp stream_tags(true, probe) do
    probe
    |> Map.get("streams", [])
    |> Enum.find(%{}, &(&1["codec_type"] == "audio"))
    |> Map.get("tags", %{})
  end

  @doc "The first of several tag keys a file carries a value for."
  @spec first(map(), [String.t()]) :: String.t() | nil
  def first(tags, keys), do: Enum.find_value(keys, &tags[&1])

  @doc "A position from a tag such as `3` or `3/12`, or nil where the value is not a number."
  @spec number(map(), [String.t()]) :: pos_integer() | nil
  def number(tags, keys) do
    with value when is_binary(value) <- first(tags, keys),
         {number, _rest} when number > 0 <- value |> String.trim() |> Integer.parse() do
      number
    else
      _no_position -> nil
    end
  end

  @doc "The number of discs in the release, from a total tag or from `n/m`."
  @spec disc_total(map()) :: pos_integer() | nil
  def disc_total(tags) do
    case first(tags, ["disctotal", "totaldiscs"]) do
      nil -> total_of(first(tags, ["disc", "discnumber"]))
      total -> number(%{"total" => total}, ["total"])
    end
  end

  defp total_of(nil), do: nil

  defp total_of(disc) do
    case String.split(disc, "/") do
      [_disc, total] -> number(%{"total" => total}, ["total"])
      _no_total -> nil
    end
  end

  @doc "The date a container states, at the precision it states it."
  @spec date(map(), [String.t()]) :: String.t() | nil
  def date(tags, keys) do
    case first(tags, keys) do
      nil -> nil
      value -> stated(String.trim(value))
    end
  end

  defp stated(<<_::binary-4, "-", _::binary-2, "-", _::binary-2, _rest::binary>> = value) do
    day = String.slice(value, 0, 10)

    case Date.from_iso8601(day) do
      {:ok, _a_day_there_is} -> day
      {:error, _no_such_day} -> nil
    end
  end

  defp stated(<<year::binary-4, "-", month::binary-2>> = value) do
    if numeric?([year, month]) and String.to_integer(month) in 1..12, do: value
  end

  defp stated(<<year::binary-4>>) do
    if numeric?([year]), do: year
  end

  defp stated(_no_date_in_an_order_its_own_form_fixes), do: nil

  defp numeric?(parts), do: Enum.all?(parts, &match?({_number, ""}, Integer.parse(&1)))

  @doc "The MusicBrainz release identifiers a file carries, distinct."
  @spec release_identifiers(map()) :: [String.t()]
  def release_identifiers(tags) do
    ["musicbrainz_albumid", "musicbrainz album id"]
    |> Enum.flat_map(&String.split(tags[&1] || "", ";"))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  @doc "The pixel dimensions of a file's first visual stream, or nil where it has none."
  @spec dimensions(map() | nil) :: {pos_integer(), pos_integer()} | nil
  def dimensions(nil), do: nil

  def dimensions(probe) do
    probe
    |> Map.get("streams", [])
    |> Enum.find(fn stream ->
      stream["codec_type"] == "video" and get_in(stream, ["disposition", "attached_pic"]) != 1
    end)
    |> case do
      %{"width" => width, "height" => height}
      when is_integer(width) and is_integer(height) and width > 0 and height > 0 ->
        {width, height}

      _no_visual_stream ->
        nil
    end
  end

  @doc "The picture a file carries of itself, as the probe read that stream, or nil."
  @spec attached_picture(map() | nil) :: map() | nil
  def attached_picture(nil), do: nil

  def attached_picture(probe) do
    probe
    |> Map.get("streams", [])
    |> Enum.find(&(get_in(&1, ["disposition", "attached_pic"]) == 1))
  end

  @doc "The chapters a container declares, each with its title and its range in milliseconds."
  @spec chapters(map() | nil) :: [map()]
  def chapters(nil), do: []

  def chapters(probe) do
    probe
    |> Map.get("chapters", [])
    |> Enum.map(fn chapter ->
      %{
        "title" => get_in(chapter, ["tags", "title"]),
        "start_ms" => milliseconds(chapter["start_time"]),
        "end_ms" => milliseconds(chapter["end_time"])
      }
    end)
    |> Enum.reject(&(&1["start_ms"] == nil or &1["end_ms"] == nil))
  end

  defp milliseconds(nil), do: nil

  defp milliseconds(seconds) when is_binary(seconds) do
    case Float.parse(seconds) do
      {value, _rest} -> round(value * 1000)
      :error -> nil
    end
  end

  @doc "The container's duration in milliseconds, or nil where it states none."
  @spec duration_ms(map()) :: non_neg_integer() | nil
  def duration_ms(probe) do
    case probe |> get_in(["format", "duration"]) |> seconds() do
      nil -> nil
      seconds -> round(seconds * 1000)
    end
  end

  defp seconds(nil), do: nil

  defp seconds(stated) when is_binary(stated) do
    case Float.parse(stated) do
      {value, ""} -> value
      _not_a_duration -> nil
    end
  end

  @doc "The track selector for each content stream."
  @spec track_selectors([map()]) :: [map()]
  def track_selectors(content_streams) do
    content_streams
    |> Enum.map_reduce(%{}, fn stream, seen ->
      identity = {
        stream["kind"],
        stream["language"],
        stream["disposition"] -- @unstable_dispositions,
        stream["channels"]
      }

      ordinal = Map.get(seen, identity, 0) + 1
      {{identity, ordinal}, Map.put(seen, identity, ordinal)}
    end)
    |> elem(0)
    |> Enum.map(fn {{kind, language, disposition, channels}, ordinal} ->
      %{
        selector_type: :track,
        stream_kind: String.to_existing_atom(kind),
        stream_language: language,
        stream_disposition: disposition,
        stream_channels: channels,
        stream_ordinal: ordinal
      }
    end)
  end

  @doc "The version of the ffprobe build, which names the probing tool's derivations."
  @spec ffprobe_version() :: String.t()
  def ffprobe_version do
    case :persistent_term.get(@key, nil) do
      nil ->
        {output, 0} = System.cmd("ffprobe", ["-version"])

        ["ffprobe", "version", version | _] =
          output |> String.split("\n") |> hd() |> String.split(" ")

        :persistent_term.put(@key, version)
        version

      version ->
        version
    end
  end
end
