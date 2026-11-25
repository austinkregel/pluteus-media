defmodule Pluteus.Matching.TelevisionTest do
  @moduledoc """
  A series and its episodes are matched by the identifier the show's match file states,
  against the IMDb copy the household holds (spec-05 §4.1, §7, §8.2, §8.4, §9.2).

  Episodes are placed by the real pipeline beside a `.plexmatch` made here, and run
  through the key, resolve and apply stages against small datasets imported the way the
  real ones are.

  Not async: holding a snapshot exchanges the `imdb` schema itself.
  """

  use Pluteus.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Pluteus.ImdbFixtures
  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Corpus
  alias Pluteus.Ingest
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Sources
  alias Pluteus.Matching.Television
  alias Pluteus.Principals

  @t0 ~U[2026-11-25 12:00:00.000000Z]

  @show "tt0118375"
  @episode "tt1154228"
  @film "tt0000001"

  setup do
    _system = Principals.system!()
    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), "imdb")) end)

    held!(
      titles([{@show, "tvSeries"}, {@episode, "tvEpisode"}, {@film, "movie"}]),
      episodes([{@episode, @show, 12, 8}])
    )

    %{inbox: inbox!()}
  end

  defp match_file(show, id, lines) do
    Enum.join(["Title: #{show}", "Year: 1997", "ImdbId: #{id}" | lines], "\n") <> "\n"
  end

  defp place!(inbox, files) do
    prefix = unique_prefix()
    for {path, bytes} <- files, do: drop!(inbox, Path.join(prefix, path), bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)

    for id <- ids,
        acquisition = Ingest.get_acquisition!(id),
        acquisition.media_class == :video,
        into: %{},
        do: {Path.relative_to(acquisition.inbox_path, prefix), id}
  end

  defp an_episode(inbox, show, id, line) do
    path = "#{show}/Season 12/1208 - The Minh Who Knew Too Much.mkv"

    place!(inbox, [
      {path, media!(:film)},
      {"#{show}/.plexmatch", match_file(show, id, [line])}
    ])
    |> Map.fetch!(path)
  end

  @line "Episode: S12E08: Season 12/1208 - The Minh Who Knew Too Much.mkv"

  defp run_stages! do
    Television.key_due()
    Television.resolve_due()
    Television.apply_due()
  end

  defp manifestation(id),
    do: Repo.get!(DigitalItem, Ingest.get_acquisition!(id).digital_item_id).manifestation_id

  defp work(id) do
    Repo.one!(
      from x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        where: e.manifestation_id == ^manifestation(id) and not e.augmentation,
        select: x.work_id
    )
  end

  defp serial(id) do
    [%{inspiration_id: serial}] = Catalog.inspirations_of(work(id))
    serial
  end

  defp serial_manifestation(id) do
    [expression] = Catalog.expressions_of(serial(id))
    [manifestation] = Catalog.manifestations_of(expression.id)
    manifestation.id
  end

  defp identifiers(res) do
    Repo.all(from n in Nomen, where: n.res_id == ^res and not is_nil(n.scheme))
    |> Map.new(&{&1.scheme, &1.nomen_string})
  end

  defp assigner(res),
    do:
      Repo.one!(
        from n in Nomen,
          where: n.res_id == ^res and n.scheme == "imdb_title",
          select: n.assigner_id
      )

  describe "§9.2. A match file's identifier is the show's, and reaches the episode" do
    test "the series' identifier on its serial work, the episode's on its own work", %{
      inbox: inbox
    } do
      id = an_episode(inbox, "King of the Hill", @show, @line)
      [%{position: position}] = Catalog.parts_of(serial_manifestation(id))

      run_stages!()

      assert identifiers(serial(id)) == %{"imdb_title" => @show}
      assert identifiers(work(id)) == %{"imdb_title" => @episode}
      assert assigner(work(id)) == Sources.agent!("imdb")

      # §9.2: the household's arrangement is the household's.
      assert [%{position: ^position}] = Catalog.parts_of(serial_manifestation(id))
    end

    test "two holdings of one episode become one work; their two series stay two", %{
      inbox: inbox
    } do
      # Filed under two names, the show is two serials to placement, and its match files
      # name one series and one episode.
      one = an_episode(inbox, "King of the Hill", @show, @line)
      other = an_episode(inbox, "King of the Hill (1997)", @show, @line)
      serials = [serial(one), serial(other)]

      run_stages!()

      [kept] = Lifecycle.live_among([work(one), work(other)]) |> MapSet.to_list()
      assert work(one) == kept and work(other) == kept
      assert manifestation(one) != manifestation(other)

      # A decision about works does not carry an episode's connection to its series, so
      # the series keep the identifier and are not equated.
      assert MapSet.new(serials) == Lifecycle.live_among(serials)
      for serial <- serials, do: assert(identifiers(serial) == %{"imdb_title" => @show})
    end

    test "a line stating a season and no episode keys the series alone", %{inbox: inbox} do
      id =
        place!(inbox, [
          {"Overlord/Specials/Clementine Part 1.mkv", media!(:film)},
          {"Overlord/.plexmatch",
           match_file("Overlord", @show, ["Episode: S01: Specials/Clementine Part 1.mkv"])}
        ])
        |> Map.fetch!("Overlord/Specials/Clementine Part 1.mkv")

      run_stages!()

      assert identifiers(work(id)) == %{}
      assert identifiers(serial(id)) == %{"imdb_title" => @show}

      # The episode carries no key, and is not read again.
      assert [%MatchRecord{state: :empty, query: query}] =
               Repo.all(from m in MatchRecord, where: m.res_id == ^work(id))

      assert query == %{}
    end
  end

  describe "§9.2, §12. What the corpus and the household disagree about is a finding" do
    test "an episode the series does not number where the household's does", %{inbox: inbox} do
      id =
        an_episode(
          inbox,
          "King of the Hill",
          @show,
          "Episode: S12E99: Season 12/1208 - The Minh Who Knew Too Much.mkv"
        )

      run_stages!()

      assert identifiers(work(id)) == %{}

      assert [finding] = Ingest.findings_for_acquisition(id)
      assert finding.kind == "episode_not_in_source"
      assert %{"series" => @show, "season" => 12, "episode" => 99} = finding.detail
    end

    test "a match file naming a title that is not a series", %{inbox: inbox} do
      id = an_episode(inbox, "King of the Hill", @film, @line)

      run_stages!()

      assert identifiers(serial(id)) == %{}

      assert [finding] = Ingest.findings_for_acquisition(id)
      assert finding.kind == "identifier_level_disagrees"

      assert %{"value" => @film, "type" => "movie", "level" => "serial_work"} =
               finding.detail
    end

    test "an identifier not of the publisher's form, which holds the holding back", %{
      inbox: inbox
    } do
      id = an_episode(inbox, "King of the Hill", "0118375", @line)

      assert [{^id, :unkeyable}] = Television.key_due()

      assert [finding] = Ingest.findings_for_acquisition(id)
      assert finding.kind == "identifier_malformed"
      assert finding.detail["values"] == ["0118375"]

      assert Television.key_due() == []
    end
  end

  describe "§5.2. What states nothing is recorded as such" do
    test "a video no match file names is recorded empty, and not read again", %{inbox: inbox} do
      %{"Films/Aladdin (1992)/Aladdin.mkv" => id} =
        place!(inbox, [{"Films/Aladdin (1992)/Aladdin.mkv", media!(:film)}])

      assert [{^id, :keyed}] = Television.key_due()
      assert Television.key_due() == []

      assert [%MatchRecord{state: :empty}] =
               Repo.all(from m in MatchRecord, where: m.res_id == ^work(id))
    end
  end
end
