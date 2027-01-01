defmodule Pluteus.Ingest.PlayThrough do
  @moduledoc "Whether a recording plays for as long as its file says it does."

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Pluteus.Assets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FlacBlocks
  alias Pluteus.Ingest.Forensics
  alias Pluteus.Ingest.Streams
  alias Pluteus.Ingest.WaveHeader
  alias Pluteus.Library
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Storage

  @allowed_ms 1_000

  @unwritten_bytes 65_536

  @header_bytes 65_536

  @estimated "Estimating duration from bitrate"

  @typedoc "What playing a recording through showed."
  @type outcome ::
          :whole
          | :short
          | :misplaced
          | :unwritten
          | :unstated
          | {:not_played, :replaced | :gone | {:unreadable, File.posix()}}

  @doc "One pass over the recordings not yet played through, a library's only in the reading hours."
  @spec pass(keyword()) :: [{Ecto.UUID.t(), outcome()}]
  def pass(opts \\ []) do
    budget =
      Keyword.get_lazy(opts, :budget_seconds, fn ->
        :pluteus |> Application.fetch_env!(Ingest) |> Keyword.fetch!(:play_budget_seconds)
      end)

    deadline = System.monotonic_time(:second) + budget
    {mounted, unmounted} = Enum.split_with(Library.roots(), &Library.mounted?/1)

    outcomes =
      if(ReadingHours.open?(), do: Enum.map(mounted, & &1.name), else: [])
      |> due()
      |> Stream.take_while(fn _id -> System.monotonic_time(:second) < deadline end)
      |> Enum.map(&{&1, Acquisition |> Repo.get!(&1) |> play()})

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    outcomes
  end

  defp due(mounted) do
    waiting =
      Repo.all(
        from a in at_hand(mounted),
          where: is_nil(a.decoded_ms),
          order_by: a.id,
          select: {a.id, a.state}
      )

    live = Lifecycle.live_among(for {id, :placed} <- waiting, do: id)

    for {id, state} <- waiting, state != :placed or MapSet.member?(live, id), do: id
  end

  @doc "The recordings whose files are in primary storage or in the library roots named."
  @spec at_hand([String.t()]) :: Ecto.Query.t()
  def at_hand(roots) do
    from a in Acquisition,
      where: a.media_class == :audio and a.state in [:stored, :identified, :placed],
      where:
        (is_nil(a.root) and not is_nil(a.inbox_released_at)) or
          (a.root in ^roots and is_nil(a.inbox_released_at) and is_nil(a.missing_since))
  end

  defp play(acquisition) do
    with :as_recorded <- as_recorded(acquisition),
         heard = hear(acquisition),
         :as_recorded <- as_recorded(acquisition) do
      record(acquisition, heard)
    else
      {:not_checked, why} -> {:not_played, why}
      {:unreadable, _error} = unreadable -> {:not_played, unreadable}
    end
  end

  defp as_recorded(%Acquisition{root: nil}), do: :as_recorded
  defp as_recorded(acquisition), do: Assets.as_recorded(acquisition.location, acquisition)

  defp hear(acquisition) do
    path = Storage.path(acquisition.location)
    {decoded_ms, said} = decode!(path)
    stated_ms = stated_ms(acquisition, path, said)
    bytes = if suspect?(stated_ms, decoded_ms), do: Forensics.examine(path)

    misplaced =
      if stated_ms != nil and short?(stated_ms, decoded_ms), do: misplaced(path, stated_ms)

    %{
      decoded_ms: decoded_ms,
      stated_ms: stated_ms,
      bytes: bytes,
      misplaced: misplaced,
      complaints: complaints(said),
      outcome:
        if(misplaced, do: :misplaced, else: outcome(acquisition, stated_ms, decoded_ms, bytes))
    }
  end

  defp suspect?(nil, _decoded_ms), do: true
  defp suspect?(stated_ms, decoded_ms), do: short?(stated_ms, decoded_ms)

  defp misplaced(path, stated_ms) do
    if from = FlacBlocks.sound_beyond(path) do
      {sound_ms, _said} = decode!(path, ["-skip_initial_bytes", "#{from}", "-f", "flac"])
      if not short?(stated_ms, sound_ms), do: %{from: from, ms: sound_ms}
    end
  end

  defp outcome(acquisition, nil, _decoded_ms, bytes) do
    if bytes["empty"] >= @unwritten_bytes and not uncompressed?(acquisition),
      do: :unwritten,
      else: :unstated
  end

  defp outcome(_acquisition, stated_ms, decoded_ms, _bytes),
    do: if(short?(stated_ms, decoded_ms), do: :short, else: :whole)

  defp short?(stated_ms, decoded_ms),
    do: stated_ms - decoded_ms > @allowed_ms or (decoded_ms == 0 and stated_ms > 0)

  defp uncompressed?(%Acquisition{streams: streams}) do
    Enum.any?(streams, &(&1["kind"] == "audio" and String.starts_with?(&1["codec"], "pcm_")))
  end

  defp stated_ms(acquisition, path, said) do
    by_header =
      if uncompressed?(acquisition),
        do: path |> Storage.leading_file(@header_bytes) |> WaveHeader.stated_ms()

    cond do
      by_header != nil -> by_header
      String.contains?(said, @estimated) -> nil
      true -> Streams.duration_ms(acquisition.probe)
    end
  end

  defp decode!(path, reading \\ []) do
    progress = Path.join(System.tmp_dir!(), "play-#{UUIDv7.generate()}.txt")

    args =
      ~w(-nostdin -nostats -loglevel level+warning -max_error_rate 1 -threads 1) ++
        reading ++
        ["-i", path, "-map", "0:a:0", "-af", "asetpts=N/SR/TB"] ++
        ["-progress", progress, "-f", "null", "-"]

    try do
      case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
        {said, 0} -> {progress |> File.read!() |> played_ms!(), String.replace_invalid(said)}
        {said, status} -> raise "ffmpeg exited #{status} decoding #{path}: #{said}"
      end
    after
      File.rm(progress)
    end
  end

  defp played_ms!(progress) do
    [microseconds] =
      ~r/^out_time_us=(.+)$/m |> Regex.scan(progress, capture: :all_but_first) |> List.last()

    round(String.to_integer(microseconds) / 1000)
  end

  defp complaints(said) do
    lines =
      said
      |> String.split("\n", trim: true)
      |> Enum.filter(&(&1 =~ ~r/\[(error|fatal|panic)\]/))
      |> Enum.map(&String.replace(&1, ~r/ @ 0x[0-9a-f]+/, ""))

    times = Enum.frequencies(lines)

    lines
    |> Enum.uniq()
    |> Enum.map_join("\n", fn line ->
      if times[line] == 1, do: line, else: "#{line} (#{times[line]} times)"
    end)
  end

  defp record(acquisition, heard) do
    if heard.complaints != "",
      do: Logger.warning("ffmpeg played #{acquisition.location}, and said: #{heard.complaints}")

    {:ok, outcome} =
      Repo.transaction(fn ->
        acquisition |> Acquisition.played_changeset(heard.decoded_ms) |> Repo.update!()
        found(acquisition, heard)
        heard.outcome
      end)

    outcome
  end

  defp found(_acquisition, %{outcome: outcome}) when outcome in [:whole, :unstated], do: :ok

  defp found(acquisition, %{outcome: outcome} = heard) do
    Ingest.record_finding(%{
      stage: :play,
      kind: kind(outcome),
      permanent: true,
      acquisition_id: acquisition.id,
      detail:
        %{
          "stated_ms" => heard.stated_ms,
          "decoded_ms" => heard.decoded_ms,
          "bytes" => heard.bytes,
          "sound_from" => heard.misplaced[:from],
          "sound_ms" => heard.misplaced[:ms],
          "said" => heard.complaints
        }
        |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
    })
  end

  defp kind(:short), do: "recording_cut_short"
  defp kind(:misplaced), do: "recording_sound_misplaced"
  defp kind(:unwritten), do: "recording_partly_unwritten"

  @doc "Forgets how long recordings play for, so that each is due to be played through."
  @spec play_again([Ecto.UUID.t()]) :: :ok
  def play_again([]), do: :ok

  def play_again(acquisition_ids) do
    {_count, _} =
      Repo.update_all(from(a in Acquisition, where: a.id in ^acquisition_ids),
        set: [decoded_ms: nil, updated_at: DateTime.utc_now()]
      )

    :ok
  end

  @doc "Clears what playing a file through found, once it no longer carries a holding."
  @spec forget(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok
  def forget(acquisition_id, principal_id) do
    now = DateTime.utc_now()

    open =
      Repo.all(
        from f in Finding,
          where: f.acquisition_id == ^acquisition_id and f.stage == :play,
          where: is_nil(f.cleared_at)
      )

    for finding <- open,
        do: finding |> Finding.clear_changeset(principal_id, now) |> Repo.update!()

    :ok
  end
end
