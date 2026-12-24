defmodule Pluteus.Catalog.WorkTypesTest do
  @moduledoc "Which attributes are significant for each type of work, and the category each type is placed under."

  use ExUnit.Case, async: true

  alias Pluteus.Catalog.WorkTypes
  alias Pluteus.Continuity
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry, as: Ingest
  alias Pluteus.Presentation

  describe "§6.5's table is the registry's" do
    test "LRM supplies five rows and the attributes it names" do
      assert WorkTypes.attributes("textual") == ~w(language intended_audience)

      assert WorkTypes.attributes("musical") -- WorkTypes.authored("musical") ==
               ~w(key medium_of_performance)

      assert WorkTypes.attributes("cartographic") == ~w(cartographic_scale projection)
      assert WorkTypes.attributes("moving_image") == ~w(aspect_ratio colourization)
      assert WorkTypes.attributes("art") == ~w(medium_of_execution)

      for type <- ~w(textual musical cartographic moving_image art) do
        assert WorkTypes.source(type) == "LRM-E2-A2"
      end
    end

    test "every other row says it was authored here" do
      for type <- WorkTypes.all() -- ~w(textual musical cartographic moving_image art) do
        assert WorkTypes.source(type) == "authored",
               "#{type} has no LRM analogue and must say so"
      end
    end

    test "a type the registry does not name raises" do
      assert_raise KeyError, fn -> WorkTypes.attributes("interpretive_dance") end
    end

    test "no type is significant in nothing" do
      for type <- WorkTypes.all() do
        assert WorkTypes.attributes(type) != []
      end
    end
  end

  describe "every category of work has a type" do
    test "the categories mapped are the categories the deployment records" do
      assert WorkTypes.categories() == Enum.sort(Continuity.Registry.categories())

      for category <- Presentation.Registry.categories_with_ratio() do
        assert category in WorkTypes.categories()
      end
    end

    test "every category placement can record is one of them" do
      for category <- Ingest.recordable_categories() do
        assert category in WorkTypes.categories(),
               "placement can record #{category}, which has no category of work"
      end
    end

    test "every mapped category names a type the registry holds" do
      for category <- WorkTypes.categories() do
        assert WorkTypes.of_category(category) in WorkTypes.all()
      end
    end

    test "a category the registry does not map raises" do
      assert_raise KeyError, fn -> WorkTypes.of_category("interpretive_dance") end
    end

    test "spec-04 §6.9 a narration is textual, because the work is the text" do
      assert WorkTypes.of_category("audiobook") == "textual"
      assert WorkTypes.of_category("podcast_episode") == "textual"
    end

    test "a comic and a game take the rows authored for them" do
      assert WorkTypes.of_category("comic_issue") == "graphic_narrative"
      assert WorkTypes.attributes("graphic_narrative") == ~w(language colourization)

      assert WorkTypes.of_category("video_game") == "software"
      assert WorkTypes.attributes("software") == ~w(platform revision)
    end

    test "§6.5 three types no category yields are reached only by correction" do
      unplaced = WorkTypes.all() -- Enum.map(WorkTypes.categories(), &WorkTypes.of_category/1)

      assert Enum.sort(unplaced) == ~w(art cartographic personal_record)
    end
  end

  describe "the scheme is its own" do
    test "Annex A.9 a work's type is recorded under a scheme of its own" do
      refute WorkTypes.scheme() == Place.category_scheme()
    end
  end
end
