defmodule Pluteus.StorageServices.Sound do
  @moduledoc "How a file's sound is sent, and whether what arrived is that sound."

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Probe
  alias Pluteus.Storage

  @doc "What a file's sound is sent in: the file itself, or a container its tracks are copied to."
  @spec sent_in(Acquisition.t()) :: String.t()
  def sent_in(%Acquisition{media_class: :audio}), do: "file"

  def sent_in(%Acquisition{probe: %{"format" => %{"format_name" => name} = format}}) do
    cond do
      "mp4" not in String.split(name, ",") -> "matroska"
      get_in(format, ["tags", "major_brand"]) == "qt  " -> "mov"
      true -> "mp4"
    end
  end

  @doc "The index, in what is sent, of the stream at an index of the file."
  @spec index_as_sent(Acquisition.t(), non_neg_integer()) :: non_neg_integer()
  def index_as_sent(%Acquisition{} = acquisition, index) do
    if sent_in(acquisition) == "file" do
      index
    else
      acquisition.probe["streams"]
      |> Enum.take(index)
      |> Enum.count(&(&1["codec_type"] == "audio"))
    end
  end

  @doc "Whether the bytes at a location are the sound of a file."
  @spec of?(String.t(), Acquisition.t()) :: boolean()
  def of?(location, %Acquisition{media_class: :audio, sample: sample, size: size})
      when is_binary(sample) do
    match?({:ok, %{size: ^size}}, Storage.stat(location)) and
      Storage.sample_file(Storage.path(location), size) == {:ok, sample}
  end

  def of?(location, %Acquisition{probe: probe}) do
    case Probe.probe(location) do
      {:ok, arrived} -> codecs(arrived) == codecs(probe) and codecs(arrived) != []
      {:error, {:ffprobe, _status, _said}} -> false
    end
  end

  defp codecs(%{"streams" => streams}),
    do: for(%{"codec_type" => "audio"} = stream <- streams, do: stream["codec_name"])
end
