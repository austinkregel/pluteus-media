defmodule Pluteus.Presentation.Waveform do
  @moduledoc """
  The shape of a recording, at a stated resolution ([spec-10] §11.4).

  Two artefacts: an **overview**, a fixed number of points however long the recording,
  and a **detail**, whose point count scales with duration (§11.4).

  **A waveform declares its own resolution.** A zoom finer than it is not offered.
  Decimating a stored waveform is done; interpolating one is not.

  A point is a peak, not a mean. Samples are decoded at a rate above the point rate, and
  the largest magnitude in each bucket is kept.
  """

  alias Pluteus.Storage

  # The decoded stream is read in chunks of this many bytes.
  @chunk_bytes 1_048_576

  @doc """
  The peaks of a recording, one per point, each from 0 to 255.

  `points` is how many to answer, which the caller computes from the profile: a fixed
  count for an overview, and the duration times the point rate for a detail.
  """
  @spec peaks(String.t(), pos_integer(), pos_integer()) ::
          {:ok, [non_neg_integer()]} | {:error, String.t(), map()}
  def peaks(location, points, sample_rate) when points > 0 do
    decoded = Path.join(System.tmp_dir!(), "waveform-#{System.unique_integer([:positive])}.pcm")

    try do
      with :ok <- decode(location, decoded, sample_rate),
           {:ok, samples} <- sample_count(decoded) do
        {:ok, bucket(decoded, samples, points)}
      end
    after
      File.rm(decoded)
    end
  end

  @doc """
  How many points a profile asks for, given the recording's duration.

  An overview states its count. A detail states a rate, and a recording shorter than one
  point at that rate gets one point.
  """
  @spec points(map(), non_neg_integer()) :: pos_integer()
  def points(%{"points" => points}, _duration_ms), do: points

  def points(%{"points_per_second" => rate}, duration_ms),
    do: max(round(duration_ms * rate / 1000), 1)

  @doc """
  The finest resolution an artefact supports, in points per second.

  Criterion 30 compares a requested zoom against this value.
  """
  @spec resolution(map()) :: float()
  def resolution(%{"points_per_second" => rate}), do: rate / 1

  def resolution(%{"points" => points, "duration_ms" => duration_ms}) when duration_ms > 0,
    do: points * 1000 / duration_ms

  @doc """
  Whether an artefact can be drawn at this many points per second without inventing
  anything.
  """
  @spec supports_zoom?(map(), number()) :: boolean()
  def supports_zoom?(descriptor, points_per_second),
    do: resolution(descriptor) >= points_per_second

  # Decoded to one channel (§20).
  defp decode(location, target, sample_rate) do
    # ffmpeg is limited to two threads.
    args =
      ~w(-loglevel error -nostdin -y -threads 2 -i) ++
        [Storage.path(location)] ++
        ["-ac", "1", "-ar", Integer.to_string(sample_rate), "-f", "s16le", target]

    case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> {:error, "waveform_not_decoded", %{status: status, output: output}}
    end
  end

  defp sample_count(decoded) do
    case File.stat(decoded) do
      {:ok, %{size: size}} when size >= 2 -> {:ok, div(size, 2)}
      {:ok, %{size: size}} -> {:error, "waveform_has_no_samples", %{bytes: size}}
      {:error, reason} -> {:error, "waveform_unreadable", %{reason: inspect(reason)}}
    end
  end

  # Samples are grouped into buckets of `samples / points` (rounded down), and each bucket
  # answers with its largest magnitude. At most `points` buckets are kept.
  defp bucket(decoded, samples, points) do
    per_point = max(div(samples, points), 1)

    decoded
    |> File.stream!([], @chunk_bytes)
    |> Stream.transform(<<>>, &split_samples/2)
    |> Stream.chunk_every(per_point)
    |> Stream.map(&to_byte(Enum.max(&1)))
    |> Enum.take(points)
  end

  defp split_samples(chunk, carry) do
    bytes = carry <> chunk
    whole = byte_size(bytes) - rem(byte_size(bytes), 2)
    <<samples::binary-size(whole), rest::binary>> = bytes

    {magnitudes(samples, []), rest}
  end

  defp magnitudes(<<sample::little-signed-16, rest::binary>>, acc),
    do: magnitudes(rest, [abs(sample) | acc])

  defp magnitudes(<<>>, acc), do: Enum.reverse(acc)

  # Maps a magnitude from 0 to 32768 onto 0 to 255.
  defp to_byte(magnitude), do: div(magnitude * 256, 32_768)
end
