defmodule Pluteus.Matching.RegistryTest do
  @moduledoc """
  spec-05 §15's registries hold together: every scheme names a level §4.1 knows, every
  corpus answers only schemes the registry holds, and the rank order starts where §5.3
  says it must.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Matching.Registry
  alias Pluteus.Surfaces.Registry, as: Surfaces

  describe "§4.1. A scheme identifies a level" do
    test "every scheme names a level the registry knows" do
      for scheme <- Registry.schemes() do
        assert Registry.level(scheme) in Registry.levels(),
               "#{scheme} names #{Registry.level(scheme)}, which is no level"
      end
    end

    test "several identifiers of one scheme at one level are ordinary for an ISRC alone" do
      # §5.4: distributors assign their own ISRCs to one recording. Every other scheme's
      # second identifier at one level is a contradiction.
      assert Enum.filter(Registry.schemes(), &Registry.several?/1) == ["isrc"]
    end

    test "a check digit is named only where §4.4 gives one" do
      assert Registry.check("isbn") == "isbn"
      assert Registry.check("iswc") == "mod10"
      assert Registry.check("musicbrainz_recording") == nil
    end

    test "every scheme MusicBrainz answers states the form its identifiers take" do
      # §4.4: the form is checked before an identifier is recorded or used as a key.
      for scheme <- Registry.answers("musicbrainz") do
        assert Registry.syntax!(scheme) in [:uuid, :isrc, :discid]
      end

      assert Registry.syntax!("isrc") == :isrc
      assert Registry.syntax!("musicbrainz_disc") == :discid
      assert_raise KeyError, fn -> Registry.syntax!("isbn") end
    end

    test "an IMDb title is at the level its type says: a series' at the serial work" do
      assert Registry.syntax!("imdb_title") == :tconst
      assert Registry.level_of_type("imdb_title", "tvSeries") == "serial_work"
      assert Registry.level_of_type("imdb_title", "tvMiniSeries") == "serial_work"
      assert Registry.level_of_type("imdb_title", "tvEpisode") == "work"
      assert Registry.level_of_type("imdb_title", "movie") == "work"

      # A type the publisher added after the registry was written is not guessed at.
      assert_raise KeyError, fn -> Registry.level_of_type("imdb_title", "podcastSeries") end
    end

    test "every scheme identifying an agent names who issues it" do
      # spec-03 §8.3 refuses two agents their issuer identifies as two, and says so by name.
      for scheme <- Registry.schemes(), Registry.level(scheme) == "agent" do
        assert is_binary(Registry.issuer!(scheme)), "#{scheme} names no issuer"
      end

      assert Registry.issuer!("musicbrainz_artist") == "MusicBrainz"
      assert_raise KeyError, fn -> Registry.issuer!("isbn") end
    end

    test "a writer naming a scheme the registry does not hold raises" do
      assert Registry.scheme!("musicbrainz_artist") == "musicbrainz_artist"
      assert_raise KeyError, fn -> Registry.scheme!("musicbrainz") end
    end
  end

  describe "§5.5, §5.7. A corpus answers registered schemes, and says how it arrives" do
    test "every scheme a corpus answers is one the registry holds" do
      for corpus <- Registry.corpora(), scheme <- Registry.answers(corpus) do
        assert scheme in Registry.schemes(), "#{corpus} answers #{scheme}, which is unknown"
      end
    end

    test "every corpus is fetched, replicated or dropped, and states its terms" do
      for corpus <- Registry.corpora() do
        assert Registry.acquisition(corpus) in [:fetched, :replicated, :dropped]
        assert Registry.terms(corpus) != ""
        assert is_boolean(Registry.advances?(corpus))
      end
    end

    test "what admits a person and not a program is dropped" do
      for corpus <- ~w(grand_comics_database no_intro redump) do
        assert Registry.acquisition(corpus) == :dropped
      end
    end

    test "GeoNames is fetched from its dump directory and verified by size alone" do
      # The publisher states no checksum, so §5.7 leaves the announced size as the check.
      assert %{
               from: "https://download.geonames.org/export/dump/",
               files: [
                 "allCountries.zip",
                 "admin1CodesASCII.txt",
                 "admin2Codes.txt",
                 "countryInfo.txt"
               ],
               verified_by: :size,
               stated_by: :last_modified,
               every_months: 1
             } = Registry.fetch!("geonames")
    end

    test "GeoNames states how its answer to a coordinate is recorded" do
      # §9.7 gives the rule and not the numbers; the registry holds the numbers.
      assert %{
               locality_accuracy_metres: 100,
               locality_within_metres: 5000,
               agreeing_places: 5,
               nearby_within_metres: 50_000,
               answering_codes: codes
             } = Registry.reverse_geocoding!("geonames")

      assert "PPL" in codes and "PPLC" in codes
      refute Enum.any?(~w(PPLH PPLCH PPLQ PPLW PPLX), &(&1 in codes))
    end

    test "MusicBrainz's core dump is fetched from the export LATEST names, by its checksum" do
      # §5.7: the publisher states a checksum, so the file's digest is compared with it.
      assert Registry.acquisition("musicbrainz") == :fetched

      assert %{
               from: "https://data.metabrainz.org/pub/musicbrainz/data/fullexport/",
               files: ["mbdump.tar.bz2"],
               verified_by: {:sha256, "SHA256SUMS"},
               stated_by: {:pointer, "LATEST"},
               every_months: 1
             } = Registry.fetch!("musicbrainz")
    end

    test "MusicBrainz holds the tables matching reads, for the schema they were written for" do
      assert %{schema_sequence: 31, tables: tables} = Registry.dump!("musicbrainz")

      for table <- ~w(recording track medium medium_cdtoc cdtoc release release_group work isrc) do
        assert table in tables
      end
    end

    test "every scheme MusicBrainz answers is read from tags, and the recording from UFID too" do
      # §9.1: in Vorbis comments MUSICBRAINZ_TRACKID is the recording, not the track.
      keys = Registry.keys!("musicbrainz")

      assert Enum.sort(Map.keys(keys.tags)) == Enum.sort(Registry.answers("musicbrainz"))
      assert "musicbrainz_trackid" in keys.tags["musicbrainz_recording"]
      assert "musicbrainz_releasetrackid" in keys.tags["musicbrainz_track"]
      assert keys.ufid_owner == "http://musicbrainz.org"
      assert keys.ufid_scheme == "musicbrainz_recording"
      assert keys.disc.sample_rate == 44_100 and keys.disc.channels == 2
    end

    test "Open Library is dated by where its latest address redirects, and verified by SHA-1" do
      # §5.7: the Internet Archive's file list states a SHA-1 for every file of an item.
      assert %{
               from: "https://archive.org/download/",
               files: [
                 "ol_dump_editions_{stated_on}.txt.gz",
                 "ol_dump_redirects_{stated_on}.txt.gz"
               ],
               verified_by: {:files_xml, "ol_dump_{stated_on}_files.xml"},
               stated_by:
                 {:redirect, "https://openlibrary.org/data/ol_dump_editions_latest.txt.gz"},
               every_months: 1
             } = Registry.fetch!("open_library")

      assert Registry.attribution!("open_library").licence_link ==
               "https://openlibrary.org/developers/licensing"
    end

    test "IMDb is dated by the run its files state, and verified by their entity tags" do
      # §5.7: the publisher states no checksum, and S3 serves each file under the tag of
      # an upload in parts of this size.
      assert %{
               from: "https://datasets.imdbws.com/",
               files: ["title.basics.tsv.gz", "title.episode.tsv.gz"],
               verified_by: {:etag, 8_388_608},
               stated_by: {:header, "x-amz-meta-run-date"},
               every_months: 1
             } = Registry.fetch!("imdb")

      assert Registry.match_file_keys!("imdb") == %{series: "imdbid"}

      assert Registry.attribution!("imdb").statement ==
               "Information courtesy of IMDb (https://www.imdb.com). Used with permission."

      assert Registry.attribution!("open_library").statement == nil
    end

    test "a file named for its snapshot's date is named, and its name read back, by it" do
      file = "ol_dump_editions_{stated_on}.txt.gz"

      assert Registry.named(file, ~D[2026-10-31]) == "ol_dump_editions_2026-10-31.txt.gz"
      assert Registry.named("mbdump.tar.bz2", ~D[2026-10-31]) == "mbdump.tar.bz2"

      assert Registry.stated_on(file, "ol_dump_editions_2026-10-31.txt.gz") ==
               {:ok, ~D[2026-10-31]}

      assert Registry.stated_on(file, "ol_dump_works_2026-10-31.txt.gz") == :error
      assert Registry.stated_on(file, "ol_dump_editions_latest.txt.gz") == :error
      assert Registry.stated_on(file, "ol_dump_editions_.gz") == :error
      assert Registry.stated_on("mbdump.tar.bz2", "mbdump.tar.bz2") == :error
    end

    test "a book's ISBN is read from an EPUB's package, in each of the four ways one says so" do
      # §9.3: what decides an identifier is an ISBN is the registry's, not the reader's.
      assert %{
               formats: ["fmt/483"],
               companions: ["metadata.opf"],
               schemes: ["isbn"],
               identifier_types: %{"onix:codelist5" => ["15"]},
               prefixes: ["urn:isbn:", "isbn:"],
               bare_prefixes: ["978", "979"]
             } = Registry.package_keys!("open_library")
    end

    test "a corpus whose entry names no address cannot be fetched" do
      assert_raise KeyError, fn -> Registry.fetch!("wikidata") end
    end
  end

  describe "§5.3. A member's assertion ranks first" do
    test "and the rest follow in the specification's order" do
      assert Registry.rank_order() == ~w(member companion embedded_tags corpus provider)
    end
  end

  describe "one list of schemes" do
    test "the interface's schemes are its own and spec-05's, listed once" do
      assert Surfaces.nomen_schemes() == ["ordering" | Registry.schemes()]
    end
  end
end
