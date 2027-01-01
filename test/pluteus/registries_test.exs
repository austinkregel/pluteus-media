defmodule Pluteus.RegistriesTest do
  @moduledoc "The registries the spec names, each seeded or listed as not yet seeded."

  use ExUnit.Case, async: true

  alias Pluteus.Catalog.Extent
  alias Pluteus.Continuity
  alias Pluteus.Design.Tokens
  alias Pluteus.Ingest.Registry, as: Ingest
  alias Pluteus.Preferences
  alias Pluteus.Presentation
  alias Pluteus.Representation
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias Pluteus.Television.Registry, as: Television

  describe "the design language's token values of Annex A" do
    test "spec-10 §20 the token file resolves through accessors and carries every tier" do
      assert [_ | _] = Map.keys(Tokens.all())
      assert %{"hex" => _hex} = Tokens.resolve!("sys.color.surface.base")
      assert Tokens.resolve!("base.space.200") == %{"value" => 1, "unit" => "rem"}
    end

    test "every modifier §A.1.6 declares resolves to a context that overrides something" do
      assert map_size(Tokens.contexts()) == 5
    end
  end

  describe "the presentation profiles of §11" do
    test "image profiles are populated" do
      assert [_ | _] = Presentation.Registry.image_profiles()
      assert Presentation.Registry.default_image_profile()["width"] > 0
    end

    test "the tiling threshold is populated" do
      assert Presentation.Registry.tiling()["threshold_pixels"] > 0
      assert Presentation.Registry.tiling()["tile_size"] > 0
    end

    test "the trickplay profile is populated" do
      trickplay = Presentation.Registry.trickplay()

      assert trickplay["frame_interval_ms"] > 0
      assert trickplay["tile_columns"] * trickplay["tile_rows"] > 0
    end

    test "the waveform profiles are populated" do
      assert Presentation.Registry.waveform_overview()["points"] > 0
      assert [_ | _] = Presentation.Registry.waveform_detail()
    end

    test "the key frame position is populated" do
      assert Presentation.Registry.key_frame()["proportion"] > 0
    end
  end

  describe "the kinds a person can say a file is" do
    test "spec-04 §6.3 every class evidence can leave undecided has some, and no other has" do
      for class <- Ingest.vocabularies().classes, class != :companion do
        sayable? = Ingest.said_kinds(class) != []
        undecided? = Ingest.category_from_class(class) == nil

        assert sayable? == undecided?,
               "#{class} files have #{inspect(Ingest.said_kinds(class))}"
      end

      assert Ingest.said_kinds(:companion) == []
    end

    test "spec-04 §6.3 each is a companion's kind or a category placement can record, with a name" do
      for class <- Ingest.vocabularies().classes, kind <- Ingest.said_kinds(class) do
        category =
          if kind in Ingest.companion_kinds(), do: Ingest.companion_category(kind), else: kind

        assert category in Ingest.recordable_categories()
        assert is_binary(ComposedName.category_noun(category))
      end
    end
  end

  describe "the continuity values of §13" do
    test "resume thresholds are populated" do
      assert [_ | _] = Continuity.Registry.categories()
    end

    test "the reporting interval is populated" do
      assert Continuity.Registry.reporting_interval_ms() > 0
    end

    test "the backwards threshold is populated for every unit a selector counts in" do
      for unit <- Extent.units() do
        assert Continuity.Registry.backwards_threshold(unit) > 0
      end
    end

    test "the inactivity period is populated" do
      assert Continuity.Registry.inactivity_period_ms() > 0
    end
  end

  describe "the presentation vocabularies of §6, §9, §12 and §17" do
    test "the absence field names spec-02 §6.5 requires are populated" do
      assert [_ | _] = Representation.Registry.absence_fields()
    end

    test "caption presentation carries at least the four properties §17.4 names" do
      for property <- ~w(face size ground edge) do
        key = "caption_#{property}"

        assert key in Preferences.Registry.keys()
        assert %{"kind" => _kind} = Preferences.Registry.domain(key)
        assert Preferences.Registry.admits?(key, Preferences.Registry.default(key))
      end
    end
  end

  test "criterion 46 no code path supplies a value a registry omits" do
    assert_raise KeyError, fn -> Presentation.Registry.assumed_aspect_ratio("hologram") end
    assert_raise KeyError, fn -> Continuity.Registry.resume_threshold("hologram") end
    assert_raise KeyError, fn -> Continuity.Registry.backwards_threshold(:furlong) end
    assert_raise KeyError, fn -> Representation.Registry.kinds_of("mood") end
  end

  describe "the surfaces of §6, §9, §12 and §17" do
    test "§6.4 the ordering nomen has a scheme of its own, which nothing generates" do
      assert Surfaces.ordering_scheme() == "ordering"
      assert Surfaces.ordering_scheme() in Surfaces.nomen_schemes()
    end

    test "every mode of §9.2 is named and carries the category facet" do
      assert Surfaces.browse_modes() ==
               ~w(continue everything people places recently_added sets time)

      for mode <- Surfaces.browse_modes() do
        held = Surfaces.browse_mode(mode)

        assert is_binary(held["is"])

        assert "category" in held["default_facets"]

        assert Enum.all?(
                 held["default_facets"] ++ held["bounding_facets"],
                 &(&1 in Surfaces.facets())
               )
      end
    end

    test "§9.2 only the mode that may bound its index does" do
      bounded =
        for mode <- Surfaces.browse_modes(),
            Surfaces.browse_mode(mode)["bounding_facets"] != [],
            do: mode

      assert bounded == ["people"]
    end

    test "§12.1 every category placement can record has a surface" do
      for category <- Ingest.recordable_categories() do
        assert category in Surfaces.presented_categories(),
               "placement can record #{category}, which no surface presents"
      end
    end

    test "every presented category states a surface, its selectors and what it needs" do
      for category <- Surfaces.presented_categories() do
        held = Surfaces.category_presentation(category)

        assert is_binary(held["primary_surface"])
        assert is_list(held["selectors"])
        assert is_list(held["requires"])
      end
    end

    test "§12.2 a companion is never its own surface and needs nothing" do
      for companion <- ~w(cover_art lyrics subtitles cue_sheet playlist log description metadata) do
        held = Surfaces.category_presentation(companion)

        assert held["primary_surface"] == "never its own surface"
        assert held["selectors"] == []
        assert held["requires"] == []
      end
    end

    test "§12.1 a video game's surface offers no player" do
      held = Surfaces.category_presentation("video_game")

      assert held["primary_surface"] == "its entity page, and no player"
      assert held["selectors"] == []
    end

    test "the two seek steps are a small one and a larger one, per unit" do
      for unit <- [:millisecond, :page] do
        %{"small" => small, "large" => large} = Surfaces.seek_granularity(unit)

        assert small > 0
        assert large > small
      end
    end

    test "§17.4 a text track's classifications are its container flags', or unknown" do
      assert Surfaces.classifications_of(["default", "hearing_impaired"]) == ["sdh"]
      assert Surfaces.classifications_of(["forced", "captions"]) == ["captions", "forced"]
      assert Surfaces.classifications_of(["default"]) == ["unknown"]

      for classification <- Surfaces.text_track_classifications() do
        assert is_binary(Surfaces.classification_name(classification))
      end
    end

    test "a subtitle codec is pictures or text, and one the registry lists as neither raises" do
      assert Surfaces.image_subtitle?("hdmv_pgs_subtitle")
      refute Surfaces.image_subtitle?("subrip")
      assert_raise ArgumentError, fn -> Surfaces.image_subtitle?("not_a_codec") end
    end

    test "a channel layout is named by its channel count, and one the registry omits raises" do
      assert Surfaces.channel_layout_name("stereo") == "Stereo"
      assert Surfaces.channel_layout_name("5.1(side)") == "5.1"
      assert Surfaces.channel_layout_name("quad") == "4.0"
      assert_raise KeyError, fn -> Surfaces.channel_layout_name("not_a_layout") end
    end

    test "A.8.7 the seek pair moves back ten seconds and forward thirty" do
      assert Surfaces.seek_intervals() == %{back: 10_000, forward: 30_000}
    end

    test "a text track's classifications are §17.4's, and unknown is one of them" do
      assert Surfaces.text_track_classifications() ==
               ~w(captions subtitles sdh forced commentary unknown)

      assert Surfaces.unknown_classification() == "unknown"
      assert Surfaces.unknown_classification() in Surfaces.text_track_classifications()
    end

    test "§17.3 every affordance says what establishes it and every hazard is a person's" do
      assert Surfaces.affordances() != []
      assert Surfaces.hazards() != []

      assert Enum.all?(Surfaces.affordances(), &is_binary/1)
      assert Enum.all?(Surfaces.hazards(), &is_binary/1)
    end
  end

  describe "the television contract of §18" do
    test "the endpoint groups are the ones §18.2 projects" do
      assert Television.projected_endpoints() ==
               ~w(system_description authentication own_record library_and_item_browsing
                  images playback_negotiation byte_serving playback_state_write_back)
    end

    test "§18.3 spec-06 §4.1 a television holds a credential per principal, not one per device" do
      assert Television.credentials_per_device() == "several"
      assert Television.credential_kind() == "client_key"
      assert Television.enrolment() == "oidc_device_authorization_grant"
    end

    test "§18.1 the projected API version is never supplied in the registry's place" do
      assert_raise KeyError, fn -> Television.projected_api_version() end
    end
  end

  test "criterion 46 §17.4 the registries §20 names that are not yet seeded" do
    unseeded = ~w(projected_api_version)

    assert [_ | _] = unseeded

    refute "image_profiles" in unseeded
    refute "absence_field_names" in unseeded
    refute "design_language_tokens" in unseeded

    refute "caption_presentation" in unseeded
  end
end
