defmodule Pluteus.Ingest.PlayThroughTest do
  @moduledoc "Whether a recording plays for as long as its file says it does."

  use Pluteus.DataCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures

  alias Pluteus.Findings
  alias Pluteus.Id3
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Ingest.Streams
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError
  alias Pluteus.Workers.PlayRecordings

  @t0 ~U[2026-12-13 12:00:00.000000Z]
  @settle 60

  @relative "An Artist/An Album/01"

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    path = Path.join(System.tmp_dir!(), "pluteus-music-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    on_exit(fn -> File.rm_rf!(path) end)

    root = %{name: "music", path: path, verification_interval_seconds: 180 * 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [root]))

    %{music: path, sentinel: sentinel}
  end

  describe "a file that states its length" do
    for recipe <- [:mp3, :flac, :wav, :alac] do
      test "#{recipe}: whole, it is no finding", %{music: music} do
        bytes = media!(unquote(recipe), tags: tags(1), duration: 8)
        whole = adopted!(music, "#{@relative}.#{extension(unquote(recipe))}", bytes)

        assert [{whole.id, :whole}] == PlayThrough.pass()
        assert_in_delta Repo.reload!(whole).decoded_ms, 8_000, 100
        assert found(whole) == []
      end
    end

    for recipe <- [:mp3, :flac, :wav] do
      test "#{recipe}: cut in half, it is a finding carrying both lengths", %{music: music} do
        bytes = media!(unquote(recipe), tags: tags(1), duration: 8)
        short = adopted!(music, "#{@relative}.#{extension(unquote(recipe))}", half(bytes))

        assert [{short.id, :short}] == PlayThrough.pass()

        assert [%Finding{} = finding] = found(short)
        assert %{stage: :play, kind: "recording_cut_short", cleared_at: nil} = finding
        assert_in_delta finding.detail["stated_ms"], 8_000, 100
        assert_in_delta finding.detail["decoded_ms"], 4_000, 500
        assert finding.detail["decoded_ms"] == Repo.reload!(short).decoded_ms
        assert finding.detail["bytes"]["size"] == short.size
      end
    end

    test "one that holds a header and no sound is a finding", %{music: music} do
      bytes = media!(:flac, tags: tags(1), duration: 8)
      silent = adopted!(music, "#{@relative}.flac", binary_part(bytes, 0, 9_000))

      assert [{silent.id, :short}] == PlayThrough.pass()
      assert [%{detail: detail}] = Ingest.findings_for_acquisition(silent.id)
      assert detail["decoded_ms"] < 500
      assert detail["said"] =~ "[error]"
      refute detail["said"] =~ "0x"
    end
  end

  describe "a FLAC whose padding is too long to state its length" do
    setup do
      {bytes, sound_from} = overpadded!(media!(:flac, tags: tags(1), duration: 8))
      %{bytes: bytes, sound_from: sound_from}
    end

    test "holding all of its sound, it is misplaced and not short",
         %{music: music, bytes: bytes, sound_from: sound_from} do
      misplaced = adopted!(music, "#{@relative}.flac", bytes)

      assert [{misplaced.id, :misplaced}] == PlayThrough.pass()

      assert [%Finding{kind: "recording_sound_misplaced", detail: detail}] = found(misplaced)
      assert detail["decoded_ms"] == 0
      assert detail["sound_from"] == sound_from
      assert_in_delta detail["sound_ms"], 8_000, 100
    end

    test "having lost its end as well, it is short",
         %{music: music, bytes: bytes, sound_from: sound_from} do
      kept = sound_from + div(byte_size(bytes) - sound_from, 2)
      short = adopted!(music, "#{@relative}.flac", binary_part(bytes, 0, kept))

      assert [{short.id, :short}] == PlayThrough.pass()
      assert [%Finding{kind: "recording_cut_short", detail: detail}] = found(short)
      refute Map.has_key?(detail, "sound_from")
    end
  end

  describe "a file that states no length" do
    test "an estimate is not compared with, so a second cover at its end is no finding",
         %{music: music} do
      bytes = headerless_mp3!(8) <> "TAG" <> undecodable(120_000)
      estimated = adopted!(music, "#{@relative}.mp3", bytes)

      assert Streams.duration_ms(estimated.probe) > 10_000

      assert [{estimated.id, :unstated}] == PlayThrough.pass()
      assert Ingest.findings_for_acquisition(estimated.id) == []
      refute is_nil(Repo.reload!(estimated).decoded_ms)
    end

    test "the padding of the tag at its head is no finding", %{music: music} do
      <<"ID3", version::binary-2, 0, _size::binary-4, rest::binary>> = bytes = headerless_mp3!(8)
      {:ok, tag} = Id3.tag_bytes(bytes)
      frames = binary_part(rest, 0, tag - 10)
      sound = binary_part(bytes, tag, byte_size(bytes) - tag)

      padding = :binary.copy(<<0>>, 262_144)
      <<a::7, b::7, c::7, d::7>> = <<byte_size(frames) + byte_size(padding)::28>>
      padded = <<"ID3", version::binary, 0, a, b, c, d>> <> frames <> padding <> sound

      tagged = adopted!(music, "#{@relative}.mp3", padded)

      assert [{tagged.id, :unstated}] == PlayThrough.pass()
      assert found(tagged) == []
    end

    test "one with a part never written is a finding", %{music: music} do
      bytes = headerless_mp3!(20)
      written = binary_part(bytes, 0, 40_000)

      holed =
        adopted!(
          music,
          "#{@relative}.mp3",
          written <> :binary.copy(<<0>>, 262_144) <> undecodable(20_000)
        )

      assert [{holed.id, :unwritten}] == PlayThrough.pass()

      assert [%Finding{stage: :play, kind: "recording_partly_unwritten", detail: detail}] =
               Ingest.findings_for_acquisition(holed.id)

      assert detail["bytes"]["empty"] >= 131_072
      refute Map.has_key?(detail, "stated_ms")
    end
  end

  describe "the pass" do
    test "a recording is played through once", %{music: music} do
      _played = adopted!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))

      assert [{_id, :whole}] = PlayThrough.pass()
      assert [] == PlayThrough.pass()
    end

    test "what its budget does not reach is the next pass's", %{music: music} do
      waiting = adopted!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))

      assert [] == PlayThrough.pass(budget_seconds: 0)
      assert is_nil(Repo.reload!(waiting).decoded_ms)
    end

    test "a file taken from the inbox is played through where it is stored" do
      inbox = inbox!()
      drop!(inbox, "#{unique_prefix()}/01.mp3", half(media!(:mp3, tags: tags(1), duration: 8)))
      [id] = acquired(acquire_settled!(inbox))

      assert {id, :short} in PlayThrough.pass()
    end

    test "a file that is no longer the one on record has nothing recorded of it",
         %{music: music} do
      adopted = adopted!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))
      File.touch!(Path.join(music, "#{@relative}.flac"), adopted.mtime + 60)

      assert [{adopted.id, {:not_played, :replaced}}] == PlayThrough.pass()
      assert is_nil(Repo.reload!(adopted).decoded_ms)
      assert Ingest.findings_for_acquisition(adopted.id) == []
    end

    test "a root that is not mounted is named, and nothing is recorded of what it holds",
         %{music: music, sentinel: sentinel} do
      adopted = adopted!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))
      File.rm!(sentinel)

      error = assert_raise NotMountedError, fn -> PlayThrough.pass() end
      assert error.message =~ "The library root music is not mounted."
      assert is_nil(Repo.reload!(adopted).decoded_ms)
      assert Ingest.findings_for_acquisition(adopted.id) == []
    end

    test "a recording in the recycle bin waits there", %{music: music} do
      {adopted, item} = placed!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))
      {:ok, _recycling} = Lifecycle.recycle(item, Principals.system!().id)

      assert [] == PlayThrough.pass()
      assert is_nil(Repo.reload!(adopted).decoded_ms)
    end

    test "a file that cannot be decoded at all raises out of the job and is no finding",
         %{music: music} do
      adopted = adopted!(music, "#{@relative}.flac", media!(:flac, tags: tags(1)))
      path = Path.join(music, "#{@relative}.flac")
      File.write!(path, undecodable(adopted.size))
      File.touch!(path, adopted.mtime)

      error = assert_raise RuntimeError, fn -> perform_job(PlayRecordings, %{}) end
      assert error.message =~ "ffmpeg exited"
      assert Ingest.findings_for_acquisition(adopted.id) == []
    end
  end

  describe "a person asks for a recording to be played through again ([spec-04] §9)" do
    setup %{music: music} do
      bytes = media!(:flac, tags: tags(1), duration: 8)
      short = adopted!(music, "#{@relative}.flac", half(bytes))
      assert [{short.id, :short}] == PlayThrough.pass()

      %{short: short, finding: finding!(short, "recording_cut_short")}
    end

    for {asked, act} <- [
          {"by clearing its finding", :clear},
          {"among the findings of its kind", :kind}
        ] do
      test "#{asked}: it is due, and is found again while it still stops early",
           %{short: short, finding: finding, actor: actor} do
        ask!(unquote(act), finding, actor.id)

        assert Repo.reload!(finding).cleared_by == actor.id
        assert [{short.id, :short}] == PlayThrough.pass()
        assert [_earlier, %{cleared_at: nil, id: again}] = found(short)
        refute again == finding.id
        assert [] == PlayThrough.pass()
      end
    end

    test "once it plays to its end, no finding is left open", %{music: music, actor: actor} do
      whole =
        adopted!(music, "An Artist/An Album/02.flac", media!(:flac, tags: tags(2), duration: 8))

      whole |> Acquisition.played_changeset(4_000) |> Repo.update!()

      misheard =
        Ingest.record_finding(%{
          stage: :play,
          kind: "recording_cut_short",
          permanent: true,
          detail: %{"stated_ms" => 8_000, "decoded_ms" => 4_000},
          acquisition_id: whole.id
        })

      assert 1 == Findings.try_again({:findings, [misheard.id]}, actor.id)
      assert [{whole.id, :whole}] == PlayThrough.pass()
      assert_in_delta Repo.reload!(whole).decoded_ms, 8_000, 100
      assert [%{cleared_at: %DateTime{}}] = found(whole)
    end

    test "one whose finding is set aside is not played", %{finding: finding, actor: actor} do
      assert 1 == Findings.set_aside({:findings, [finding.id]}, actor.id)
      assert 0 == Findings.try_again({:kind, "recording_cut_short"}, actor.id)
      assert [] == PlayThrough.pass()
    end

    test "one whose finding is resolved for a later file keeps the length it played for",
         %{short: short, finding: finding, actor: actor} do
      :ok = PlayThrough.forget(short.id, actor.id)

      assert Repo.reload!(finding).cleared_at
      assert Repo.reload!(short).decoded_ms == finding.detail["decoded_ms"]
      assert [] == PlayThrough.pass()
    end

    defp ask!(:clear, finding, principal),
      do: {:ok, _cleared} = Ingest.clear_finding(finding.id, principal)

    defp ask!(:kind, finding, principal),
      do: 1 = Findings.try_again({:kind, finding.kind}, principal)
  end

  describe "a whole copy takes a short one's place ([spec-04] §4.9)" do
    test "at its own path: the finding is resolved, and the new file is played through",
         %{music: music} do
      bytes = media!(:flac, tags: tags(1), duration: 8)
      {short, _item} = placed!(music, "#{@relative}.flac", half(bytes))
      assert [{short.id, :short}] == PlayThrough.pass()

      File.write!(Path.join(music, "#{@relative}.flac"), bytes)
      pass_at!(@settle * 2)
      pass_at!(@settle * 3)

      refute is_nil(finding!(short, "recording_cut_short").cleared_at)
      assert [{new_id, :whole}] = PlayThrough.pass()
      refute new_id == short.id
    end

    test "under another name: the finding is resolved once the new file is placed",
         %{music: music} do
      bytes = media!(:flac, tags: tags(1), duration: 8)
      {short, item} = placed!(music, "#{@relative}.flac", half(bytes))
      assert [{short.id, :short}] == PlayThrough.pass()

      File.rm!(Path.join(music, "#{@relative}.flac"))
      File.write!(Path.join(music, "#{@relative} - A Song.flac"), bytes)
      pass_at!(@settle * 2)
      pass_at!(@settle * 3)
      assert is_nil(finding!(short, "recording_cut_short").cleared_at)

      assert [{new_id, :placed}] = Place.place_due(inbox!())
      assert Repo.get!(Acquisition, new_id).digital_item_id == item
      refute is_nil(finding!(short, "recording_cut_short").cleared_at)
    end
  end

  defp found(acquisition),
    do: Enum.filter(Ingest.findings_for_acquisition(acquisition.id), &(&1.stage == :play))

  defp finding!(acquisition, kind),
    do: Enum.find(Ingest.findings_for_acquisition(acquisition.id), &(&1.kind == kind))

  defp overpadded!(<<"fLaC", blocks::binary>>) do
    {blocks, sound} = unended(blocks, <<>>)
    stated = 100
    padding = :binary.copy(<<0>>, stated + 0x1000000)
    head = "fLaC" <> blocks <> <<1::1, 1::7, stated::24>> <> padding
    {head <> sound, byte_size(head)}
  end

  defp unended(<<last::1, type::7, length::24, rest::binary>>, before) do
    <<body::binary-size(^length), rest::binary>> = rest
    blocks = before <> <<0::1, type::7, length::24>> <> body
    if last == 1, do: {blocks, rest}, else: unended(rest, blocks)
  end

  defp half(bytes), do: binary_part(bytes, 0, div(byte_size(bytes), 2))

  defp extension(:alac), do: "m4a"
  defp extension(recipe), do: Atom.to_string(recipe)

  defp tags(track),
    do: %{"album" => "An Album", "album_artist" => "An Artist", "track" => "#{track}"}

  defp headerless_mp3!(seconds) do
    path = Path.join(System.tmp_dir!(), "headerless-#{System.unique_integer([:positive])}.mp3")

    args =
      ~w(-loglevel error -f lavfi -i sine=duration=#{seconds} -c:a libmp3lame -b:a 128k) ++
        ["-write_xing", "0", "-metadata", "album=An Album", "-metadata", "track=1", path]

    {"", 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    bytes = File.read!(path)
    File.rm!(path)
    bytes
  end

  defp adopted!(music, relative, bytes) do
    path = Path.join(music, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    pass_at!(0)
    pass_at!(@settle)

    Repo.one!(from a in Acquisition, where: a.root == "music" and a.inbox_path == ^relative)
  end

  defp placed!(music, relative, bytes) do
    adopted = adopted!(music, relative, bytes)
    assert [{_id, :placed}] = Place.place_due(inbox!())
    placed = Repo.reload!(adopted)
    {placed, placed.digital_item_id}
  end

  defp pass_at!(seconds),
    do: Adopt.pass(now: DateTime.add(@t0, seconds, :second), settle_seconds: @settle)
end
