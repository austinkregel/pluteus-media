defmodule Pluteus.Library.FilmsAndExtrasTest do
  @moduledoc "What a library root's name says of its files, and the extras of films and series."

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures

  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Grouping
  alias Pluteus.Catalog.Profile
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Principals
  alias Pluteus.Serials
  alias Pluteus.Storage.Mount

  @moduletag :no_actor

  @t0 ~U[2026-12-27 12:00:00.000000Z]
  @settle 60

  setup do
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    roots = for name <- ["movies", "live-action"], into: %{}, do: {name, a_root!(name)}

    Application.put_env(
      :pluteus,
      Library,
      Keyword.put(configured, :roots, Map.values(roots))
    )

    %{movies: roots["movies"], shows: roots["live-action"]}
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(path) end)
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")

    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp filed!(root, files) do
    for {relative, bytes} <- files do
      path = Path.join(root.path, relative)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, bytes)
    end
  end

  defp placed!(at \\ 0) do
    Adopt.pass(now: DateTime.add(@t0, at, :second), settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(@t0, at + @settle, :second), settle_seconds: @settle)
    Place.place_due(inbox!())

    Map.new(Repo.all(from a in Acquisition, where: not is_nil(a.root)), &{&1.inbox_path, &1})
  end

  defp clip(duration), do: media!(:film, duration: duration)

  defp extra_of(acquisition),
    do: Catalog.associated(manifestation_of(acquisition), Place.extra_link())

  defp listed do
    {:ok, everything} = Query.parse("everything", %{})
    MapSet.new(Entries.held(everything))
  end

  describe "spec-04 §6.3 a library root's name is its outermost directory" do
    test "a video in the films' root is a film", %{movies: movies} do
      film = "Arrival (2016)/Arrival (2016) WEBDL-1080p.mkv"
      filed!(movies, %{film => clip(1)})

      assert %{^film => %Acquisition{state: :placed, category: "film"}} = placed!()
    end

    test "a video in a series' root is an episode of the series its folder names",
         %{shows: shows} do
      episode = "Home Improvement/Home Improvement Season 1/Home Improvement - 101 - Pilot.avi"
      filed!(shows, %{episode => clip(1)})

      assert %{^episode => %Acquisition{state: :placed, category: "television_episode"} = placed} =
               placed!()

      assert ["Home Improvement"] ==
               for(n <- Catalog.nomens_for(series_of(placed)), do: n.nomen_string)
    end

    test "an episode its match file does not name joins the series that match file names",
         %{shows: shows} do
      named = "Doctor Who (2005)/Season 1/101.mkv"
      other = "Doctor Who (2005)/Specials/The Church on Ruby Road.mkv"

      filed!(shows, %{
        named => clip(1),
        other => clip(2),
        "Doctor Who (2005)/.plexmatch" => "Title: Doctor Who\nEpisode: S01E01: Season 1/101.mkv\n"
      })

      placed = placed!()

      assert series_of(placed[named]) == series_of(placed[other])
    end

    test "a sample is not a film, and neither is a numbered episode kept among films",
         %{movies: movies} do
      kept = [
        "Coco.2017.2160p/Sample/coco.2017.2160p.sample.mkv",
        "Strange World 2022/Sample,Screens/Strange World 2022 (Sample).mkv",
        "Violet Evergarden Movie/01. Season 1 + OVA/S01E04-You Won't be a Tool.mkv"
      ]

      filed!(movies, for({path, n} <- Enum.with_index(kept, 1), do: {path, clip(n)}))
      placed = placed!()

      for path <- kept do
        assert %Acquisition{state: :stored, category: nil} = placed[path]

        assert [%{kind: "category_undecided"}] =
                 Ingest.findings_for_acquisition(placed[path].id)
      end
    end
  end

  describe "spec-04 §6.5 an extra belongs to the film or series it came with" do
    test "a film's extras are linked to it, whichever is placed first", %{movies: movies} do
      film = "Cars (2006) (1080p)/Cars (2006).mkv"
      scenes = "Cars (2006) (1080p)/Featurettes/Deleted Scenes.mkv"
      trailer = "Cars (2006) (1080p)/Cars (2006)-trailer.mkv"
      filed!(movies, %{scenes => clip(1), trailer => clip(2)})

      waiting = placed!()
      assert %{category: "extra", state: :placed} = waiting[scenes]
      assert %{category: "extra", state: :placed} = waiting[trailer]
      assert extra_of(waiting[scenes]) == []
      assert work_of(waiting[scenes]) in listed()

      filed!(movies, %{film => clip(3)})
      placed = placed!(1_000)

      assert placed[film].category == "film"
      assert extra_of(placed[scenes]) == [manifestation_of(placed[film])]
      assert extra_of(placed[trailer]) == [manifestation_of(placed[film])]
      assert Serials.extra_of(work_of(placed[scenes])) == work_of(placed[film])

      principal = Principals.system!().id

      assert ["Cars (2006)-trailer", "Deleted Scenes"] ==
               for(e <- Serials.extras(work_of(placed[film]), principal, %Profile{}), do: e.name)

      assert work_of(placed[film]) in listed()
      refute work_of(placed[scenes]) in listed()
    end

    test "a season's extras, however deep, belong to the series and are none of its episodes",
         %{shows: shows} do
      season = "Lost/Lost (2004) Season 4 S04 + Extras (1080p)"
      episode = "#{season}/Lost S04E01.mkv"
      deep = "#{season}/Lost S04 Extras/Hidden Extras/An Outtake.mkv"
      filed!(shows, %{episode => clip(1), deep => clip(2)})

      placed = placed!()
      series = series_of(placed[episode])

      assert placed[episode].category == "television_episode"
      assert placed[deep].category == "extra"
      assert extra_of(placed[deep]) == [Serials.gathering(series)]

      principal = Principals.system!().id
      assert [%{name: "Lost S04E01"}] = Serials.members(series, principal, %Profile{})
      assert [%{name: "An Outtake"}] = Serials.extras(series, principal, %Profile{})
    end

    test "an extra in a folder of two films is linked to neither, and says so",
         %{movies: movies} do
      extra = "Two Films/Extras/Making Of.mkv"

      filed!(movies, %{
        "Two Films/One.mkv" => clip(1),
        "Two Films/Another.mkv" => clip(2),
        extra => clip(3)
      })

      placed = placed!()

      assert extra_of(placed[extra]) == []

      assert [%{kind: "extra_of_several", cleared_at: nil}] =
               Ingest.findings_for_acquisition(placed[extra].id)
    end

    test "an extra is linked once the other film has moved to a folder of its own",
         %{movies: movies} do
      extra = "Two Films/Extras/Making Of.mkv"

      filed!(movies, %{
        "Two Films/One.mkv" => clip(1),
        "Two Films/Another.mkv" => clip(2),
        extra => clip(3)
      })

      placed!()
      File.mkdir_p!(Path.join(movies.path, "Another"))

      File.rename!(
        Path.join(movies.path, "Two Films/Another.mkv"),
        Path.join(movies.path, "Another/Another.mkv")
      )

      placed = placed!(1_000)

      assert extra_of(placed[extra]) == [manifestation_of(placed["Two Films/One.mkv"])]

      assert [%{kind: "extra_of_several", cleared_at: %DateTime{}}] =
               Ingest.findings_for_acquisition(placed[extra].id)
    end

    test "an extra waits for its own film, not another in the folder above" do
      assert %{category: "extra", extra_of: ["Pixar/Cars"]} =
               Registry.path_evidence("movies", "Pixar/Cars/Featurettes/Graphics.mkv", :video)

      assert %{category: "extra", extra_of: ["Lost/Season 1", "Lost"]} =
               Registry.path_evidence("live-action", "Lost/Season 1/Extras/A/B.mkv", :video)
    end

    test "an extras folder with no film or series above it decides nothing" do
      assert Registry.path_evidence("movies", "Extras/Graphics.mkv", :video) == nil
      assert Registry.path_evidence("music", "An Artist/Extras/Clip.mkv", :video) == nil
    end
  end

  defp series_of(episode), do: Grouping.grouping_of(work_of(episode))

  defp work_of(acquisition), do: Catalog.work_of(manifestation_of(acquisition))

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
end
