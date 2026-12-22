defmodule Pluteus.PreferencesTest do
  @moduledoc "A principal's own presentation preferences, each within its registry domain."

  use Pluteus.DataCase, async: true

  alias Pluteus.Design.Tokens
  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias Pluteus.Principals

  setup do
    {:ok, other} = Principals.create_principal(%{role: "member"})

    %{other: other}
  end

  describe "spec-10 §20. No value a registry omits" do
    test "every key the registry names has a domain and a default inside it" do
      for key <- Registry.keys() do
        assert %{"kind" => kind} = Registry.domain(key)
        assert kind in ~w(one_of number language_range)

        assert Registry.admits?(key, Registry.default(key)),
               "#{key}'s default is outside its own domain"
      end
    end

    test "the database's key check and the registry agree" do
      %{rows: [[definition]]} =
        Repo.query!(
          "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = $1",
          ["preference_key_is_known"]
        )

      for key <- Registry.keys() do
        assert definition =~ "'#{key}'", "#{key} is in the registry and not in the check"
      end

      quoted = Regex.scan(~r/'([a-z_]+)'/, definition, capture: :all_but_first)

      assert quoted |> List.flatten() |> Enum.sort() == Registry.keys()
    end

    test "§9.2 seven modes are each hideable, and nothing else is" do
      modes = ~w(continue recently_added people places time sets everything)

      for mode <- modes do
        assert "browse_#{mode}" in Registry.keys()
        assert Registry.default("browse_#{mode}") == "shown"
        assert Registry.admits?("browse_#{mode}", "hidden")
      end

      hideable = Enum.filter(Registry.keys(), &String.starts_with?(&1, "browse_"))

      assert length(hideable) == length(modes)
    end

    test "§17.4 caption presentation is adjustable in every property the deployment draws" do
      for property <- ~w(caption_face caption_size caption_ground caption_edge) do
        assert property in Registry.keys()
      end

      assert Registry.admits?("caption_ground", "none")
      assert Registry.admits?("caption_edge", "outline")
      refute Registry.admits?("caption_ground", "transparent")
    end

    test "spec-10 §6.1 a language range is admitted, and the reserved value with it" do
      for range <- ~w(en en-GB en-Latn-GB de zh-Hans-CN any) do
        assert Registry.admits?("language", range), "#{range} is a language range"
      end

      for value <- ["en_GB", "en-", "-en", "toolongsubtag", "en GB", ""] do
        refute Registry.admits?("language", value), "#{inspect(value)} is not a language range"
      end
    end

    test "spec-01 §7.4 the wildcard range is refused, because it is not the absence of a preference" do
      refute Registry.admits?("language", "*")

      assert Registry.default("language") == Registry.reserved("language")
    end

    test "a key whose domain reserves nothing raises rather than answering a value" do
      assert_raise KeyError, fn -> Registry.reserved("theme") end
    end

    test "A.3.6's nine reading properties are each settable, and nothing else is" do
      properties =
        ~w(face size line_height measure letter_spacing word_spacing
           alignment hyphenation theme)

      for property <- properties do
        assert "reading_#{property}" in Registry.keys()
      end

      settable = Enum.filter(Registry.keys(), &String.starts_with?(&1, "reading_"))

      assert length(settable) == length(properties)
    end

    test "the three defaults A.3.6 states are the three it holds" do
      assert Registry.default("reading_line_height") == "1.55"
      assert Registry.default("reading_alignment") == "start"
      assert Registry.default("reading_hyphenation") == "off"

      assert Registry.admits?("reading_alignment", "justify")
      assert Registry.admits?("reading_hyphenation", "on")
    end

    test "a reading face is one of the families the design language holds" do
      families =
        Tokens.all()
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "sys.type.family."))
        |> Enum.map(&String.replace_prefix(&1, "sys.type.family.", ""))

      %{"values" => offered} = Registry.domain("reading_face")

      assert Enum.sort(offered) == Enum.sort(families)
    end

    test "the reading face defaults to the family the token file gives reading" do
      reading = Registry.default("reading_face")

      assert Tokens.fetch!("sys.type.family.#{reading}")["$description"] =~ "Long-form reading"
    end

    test "A.3.6 a dyslexia face is neither a default nor a label" do
      %{"values" => offered} = Registry.domain("reading_face")

      for value <- offered do
        refute value =~ "dyslex"
      end
    end

    test "reading measures and spacings stay inside their stated bounds" do
      assert Registry.admits?("reading_line_height", "1.15")
      refute Registry.admits?("reading_line_height", "1.14")
      assert Registry.admits?("reading_measure", "45")
      refute Registry.admits?("reading_measure", "91")
      assert Registry.admits?("reading_letter_spacing", "0.2")
      refute Registry.admits?("reading_letter_spacing", "-0.1")
    end

    test "a key outside the registry is refused", %{actor: actor} do
      assert {:error, changeset} = Preferences.set(actor.id, "favourite_colour", "blue")
      assert "is invalid" in errors_on(changeset).key
    end

    test "a value outside its key's domain is refused", %{actor: actor} do
      assert {:error, changeset} = Preferences.set(actor.id, "motion", "sideways")
      assert ["is outside motion's domain"] = errors_on(changeset).value
    end

    test "a number outside its bounds is refused, and one inside is taken", %{actor: actor} do
      assert {:error, _changeset} = Preferences.set(actor.id, "text_size", "99")
      assert {:error, _changeset} = Preferences.set(actor.id, "text_size", "201")
      assert {:error, _changeset} = Preferences.set(actor.id, "text_size", "large")
      assert {:ok, _preference} = Preferences.set(actor.id, "text_size", "150")
    end
  end

  describe "spec-10 §14.5. A principal's own, and no other's" do
    test "one principal's preference does not reach another", %{actor: actor, other: other} do
      {:ok, _set} = Preferences.set(actor.id, "motion", "reduced")

      assert Preferences.held(actor.id, "motion") == "reduced"
      assert Preferences.held(other.id, "motion") == Registry.default("motion")
      refute Preferences.held_by(other.id)["motion"] == "reduced"
    end

    test "nothing here reads across principals" do
      arities = Preferences.__info__(:functions)

      assert Enum.sort(arities) == [
               forget: 2,
               held: 2,
               held_by: 1,
               set: 3,
               set_many: 2
             ]
    end

    test "a preference writes no change-feed entry", %{actor: actor} do
      before = Repo.aggregate("catalog_writes", :count)

      {:ok, _set} = Preferences.set(actor.id, "contrast", "more")

      assert Repo.aggregate("catalog_writes", :count) == before
    end
  end

  describe "Defaults come from the registry, and an unset preference is an absent row" do
    test "a principal who has set nothing is answered every default", %{actor: actor} do
      assert Preferences.held_by(actor.id) == Registry.defaults()
      assert Repo.aggregate(Preferences.Preference, :count) == 0
    end

    test "setting replaces rather than accumulating", %{actor: actor} do
      {:ok, _first} = Preferences.set(actor.id, "theme", "light")
      {:ok, _second} = Preferences.set(actor.id, "theme", "dark")

      assert Preferences.held(actor.id, "theme") == "dark"
      assert Repo.aggregate(Preferences.Preference, :count) == 1
    end

    test "forgetting returns a preference to its default", %{actor: actor} do
      {:ok, _set} = Preferences.set(actor.id, "density", "compact")
      :ok = Preferences.forget(actor.id, "density")

      assert Preferences.held(actor.id, "density") == "comfortable"
      assert Repo.aggregate(Preferences.Preference, :count) == 0
    end
  end

  describe "A set is written whole or not at all" do
    test "several preferences land together", %{actor: actor} do
      assert {:ok, held} =
               Preferences.set_many(actor.id, %{"theme" => "light", "motion" => "reduced"})

      assert held["theme"] == "light"
      assert held["motion"] == "reduced"
    end

    test "one bad value leaves every other unwritten", %{actor: actor} do
      assert {:error, "motion", _changeset} =
               Preferences.set_many(actor.id, %{"theme" => "light", "motion" => "sideways"})

      assert Preferences.held(actor.id, "theme") == Registry.default("theme")
      assert Repo.aggregate(Preferences.Preference, :count) == 0
    end
  end
end
