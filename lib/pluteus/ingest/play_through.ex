defmodule Pluteus.Ingest.PlayThrough do
  @moduledoc """
  Whether a recording plays for as long as its file says it does (spec-04 §5.4).

  A download that stopped partway is often a file any player opens: its header and its
  tags are there, a probe reads them and answers with the full length, and the sound
  stops after fourteen seconds. Only decoding it to its end shows that.

  Each recording is decoded once, the length that came out is recorded on its
  acquisition, and one that falls short of what its file states is a finding. The file is
  only read, and a recording found short stays in the library as it is.

  ## What a file states

  A length is compared only where the file states one. ffprobe answers with a length for
  a file that states none too, by dividing its size by its bitrate, and that counts every
  byte as sound: a second copy of the cover at a file's end makes the estimate longer
  than the song. So an estimate is not a statement.

  A file that states no length is a finding where part of it was never written: compressed
  sound has no long stretch of zeros in it, and a download that never finished does. The
  padding of the tag at a file's head is zeros too, and is not counted. Uncompressed sound
  holds zeros wherever it is silent, so one that states no length says nothing either way.

  ## Sound its file does not lead to

  A FLAC can hold all of its sound where its header does not say it is
  (`Pluteus.Ingest.FlacBlocks`). Nothing of it plays and nothing of it is missing, so one
  found short is decoded from where its sound is, and is said to be misplaced where that
  plays for the stated length.

  Due work is found from recorded state: every recording nothing has been decoded from,
  with no uncleared finding at this stage holding it back.
  """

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
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Storage

  # How far short of its stated length a recording may play before it is said to be short.
  # Encoders pad a recording's ends and decoders trim them, and a damaged frame is a few
  # hundredths of a second.
  @allowed_ms 1_000

  # How many bytes of zeros compressed sound does not hold: a whole block of what
  # `Forensics` reads, where a few at a file's end are a tag's unfilled fields.
  @unwritten_bytes 65_536

  # Enough of a WAV's start to hold everything a writer puts before its sound.
  @header_bytes 65_536

  # What ffmpeg says where the length it answers with is its own arithmetic. Its probe
  # reports an estimate and a statement in the same field.
  @estimated "Estimating duration from bitrate"

  @typedoc """
  What playing a recording through showed:

    * `:whole` — it plays for as long as it says
    * `:short` — less of it plays than it says there is, its end missing or parts of it
    * `:misplaced` — all of it is there, and its file does not lead to it
    * `:unwritten` — it states no length, and part of it was never written
    * `:unstated` — it states no length, and nothing says it is not whole
    * `{:not_played, why}` — the file is not the one on record, so nothing was recorded
  """
  @type outcome ::
          :whole
          | :short
          | :misplaced
          | :unwritten
          | :unstated
          | {:not_played, atom()}
          | {:crashed, String.t()}

  @doc """
  One pass over the recordings not yet played through.

  Options:

    * `:budget_seconds` — how long the pass may go on starting recordings. Those it does
      not reach are the next pass's.

  A library root that is not mounted is passed over, and the pass then raises naming it.
  """
  @spec pass(keyword()) :: [{Ecto.UUID.t(), outcome()}]
  def pass(opts \\ []) do
    budget =
      Keyword.get_lazy(opts, :budget_seconds, fn ->
        :pluteus |> Application.fetch_env!(Ingest) |> Keyword.fetch!(:play_budget_seconds)
      end)

    deadline = System.monotonic_time(:second) + budget
    {mounted, unmounted} = Enum.split_with(Library.roots(), &Library.mounted?/1)

    outcomes =
      mounted
      |> Enum.map(& &1.name)
      |> due()
      |> Stream.take_while(fn _id -> System.monotonic_time(:second) < deadline end)
      |> Enum.map(&{&1, Acquisition |> Repo.get!(&1) |> play()})

    Enum.each(unmounted, &Library.ensure_mounted!/1)
    outcomes
  end

  # The recordings to play through whose bytes are where their record says. One placed whose
  # asset has been recycled is the recycle bin's, and its bytes may be gone.
  defp due(mounted) do
    waiting =
      Repo.all(
        from a in at_hand(mounted),
          where: a.media_class == :audio and is_nil(a.decoded_ms),
          where: a.state in [:stored, :identified, :placed],
          where: a.id not in subquery(held_back()),
          order_by: a.id,
          select: {a.id, a.state}
      )

    live = Lifecycle.live_among(for {id, :placed} <- waiting, do: id)

    for {id, state} <- waiting, state != :placed or MapSet.member?(live, id), do: id
  end

  # In primary storage once taken from the inbox, and in a mounted library root while the
  # root still holds them.
  defp at_hand(mounted) do
    from a in Acquisition,
      where:
        (is_nil(a.root) and not is_nil(a.inbox_released_at)) or
          (a.root in ^mounted and is_nil(a.inbox_released_at) and is_nil(a.missing_since))
  end

  defp held_back do
    from f in Finding,
      where: f.stage == :play and f.kind == "crashed" and is_nil(f.cleared_at),
      select: f.acquisition_id
  end

  # The file is looked at before and after it is decoded, so a length is recorded only of
  # the file on record. Both looks are outside what is recorded as a crash: they raise
  # where the root has gone, which stops the pass and is nothing about this recording.
  defp play(acquisition) do
    with :as_recorded <- as_recorded(acquisition),
         heard when is_map(heard) <-
           Ingest.isolated(:play, %{acquisition_id: acquisition.id}, fn -> hear(acquisition) end),
         :as_recorded <- as_recorded(acquisition) do
      record(acquisition, heard)
    else
      {:crashed, _message} = crashed -> crashed
      {:not_checked, why} -> {:not_played, why}
      :unreadable -> {:not_played, :unreadable}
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

  # Where all of the stated sound is, if it is somewhere the file does not lead to. A file
  # can have lost its end as well, and is then short as any other is.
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

  # ffprobe names every uncompressed codec by how it lays its samples out, after this.
  defp uncompressed?(%Acquisition{streams: streams}) do
    Enum.any?(streams, &(&1["kind"] == "audio" and String.starts_with?(&1["codec"], "pcm_")))
  end

  # A WAV's header is asked first, since a probe of one cut short answers with the length of
  # what is left. Its arithmetic is exact for uncompressed sound alone, where every second
  # takes the same bytes.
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

  # Decoded to nothing, for the length that comes out. Each frame is stamped by the samples
  # before it, so a gap in the file's own timestamps is not counted as sound. Progress is
  # written to a file of its own, so what ffmpeg says is all there is on its output. ffmpeg
  # fails a file most of whose frames are damaged, and how much of one plays is the question
  # here, so no share of them is too many. `reading` is how the file is to be read, where
  # that is not how it says to.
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

  # The last report is of the whole. `out_time_us` is in microseconds.
  defp played_ms!(progress) do
    [microseconds] =
      ~r/^out_time_us=(.+)$/m |> Regex.scan(progress, capture: :all_but_first) |> List.last()

    round(String.to_integer(microseconds) / 1000)
  end

  # What ffmpeg complained of, each thing once with how often: a damaged file says the same
  # of every frame. Where in memory its decoder was is part of each line, and left out.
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

  @doc """
  Clears what playing a file through found, once that file no longer carries a holding:
  it was replaced, or a later file has taken its place, and is played through itself.
  """
  @spec forget(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok
  def forget(acquisition_id, principal_id) do
    open =
      Repo.all(
        from f in Finding,
          where: f.acquisition_id == ^acquisition_id and f.stage == :play,
          where: is_nil(f.cleared_at),
          select: f.id
      )

    for id <- open, do: {:ok, _cleared} = Ingest.clear_finding(id, principal_id)
    :ok
  end
end
