defmodule Pluteus.Catalog.SelectionTest do
  @moduledoc "The expression a principal is given for a work, and how many others there were."

  use Pluteus.DataCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Representative
  alias Pluteus.Catalog.Selection
  alias Pluteus.Ingest.Place
  alias Pluteus.Preferences
  alias Pluteus.Principals

  setup do
    {:ok, principal} = Principals.create_principal(%{role: "member"})

    %{principal: principal, profile: %Profile{}}
  end

  defp a_film_in_two_languages do
    {:ok, %{work: work, expression: russian, manifestation: manifestation}} =
      Catalog.create_work(%{nomen_string: "The Dig", language: "ru"})

    {:ok, _category} = Catalog.categorize(work.id, Place.category_scheme(), "film", :automatic)

    {:ok, %{expression: english}} =
      Catalog.add_expression_embodied_in(work.id, manifestation.id, %{
        nomen_string: "The Dig",
        language: "en"
      })

    %{work: work, russian: russian, english: english}
  end

  describe "§8.1. The action resolves without asking" do
    test "a work with one expression answers it and no alternatives", %{
      principal: principal,
      profile: profile
    } do
      {:ok, %{work: work, expression: only}} = Catalog.create_work("Kind of Blue")

      assert %{expression: chosen, alternatives: 0, by: :only} =
               Selection.for_principal(work.id, principal.id, profile)

      assert chosen.id == only.id
    end

    test "a work with two expressions states that there is one alternative", %{
      principal: principal,
      profile: profile
    } do
      %{work: work} = a_film_in_two_languages()

      assert %{alternatives: 1} = Selection.for_principal(work.id, principal.id, profile)
    end

    test "§5.2 a work the household holds no file for has nothing to act on", %{
      principal: principal,
      profile: profile
    } do
      {:ok, %{work: work}} = Catalog.create_work("A film nobody has")

      assert %{digital_item: nil} = Selection.for_principal(work.id, principal.id, profile)
    end

    test "a work with no expression raises rather than answering nothing", %{
      principal: principal,
      profile: profile
    } do
      {:ok, %{res: work}} = Catalog.create_named_res(:work, "An empty work")

      assert_raise ArgumentError, fn ->
        Selection.for_principal(work.id, principal.id, profile)
      end
    end
  end

  describe "what the principal chose comes first" do
    test "a recorded choice outranks the preference and the distance", %{
      principal: principal,
      profile: profile
    } do
      %{work: work, russian: russian, english: english} = a_film_in_two_languages()
      {:ok, _set} = Preferences.set(principal.id, "audio_language", "en")
      {:ok, _chosen} = Selection.choose(principal.id, work.id, russian.id)

      assert %{expression: answered, by: :chosen} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == russian.id
      refute answered.id == english.id
    end

    test "choosing again replaces the answer", %{principal: principal, profile: profile} do
      %{work: work, russian: russian, english: english} = a_film_in_two_languages()

      {:ok, _first} = Selection.choose(principal.id, work.id, russian.id)
      {:ok, _second} = Selection.choose(principal.id, work.id, english.id)

      assert %{expression: answered} = Selection.for_principal(work.id, principal.id, profile)
      assert answered.id == english.id
    end

    test "an expression that does not realize the work is refused", %{principal: principal} do
      %{work: work} = a_film_in_two_languages()
      {:ok, %{expression: elsewhere}} = Catalog.create_work("Another film")

      assert {:error, changeset} = Selection.choose(principal.id, work.id, elsewhere.id)
      assert "does not realize that work" in errors_on(changeset).expression_id
    end

    test "one principal's choice does not reach another", %{principal: principal} do
      %{work: work, russian: russian} = a_film_in_two_languages()
      {:ok, other} = Principals.create_principal(%{role: "member"})

      {:ok, _chosen} = Selection.choose(principal.id, work.id, russian.id)

      assert Selection.chosen(principal.id, work.id) == russian.id
      assert Selection.chosen(other.id, work.id) == nil
    end
  end

  describe "what the work is comes next" do
    test "the expression nearest the canonical form answers", %{
      principal: principal,
      profile: profile
    } do
      %{work: work, russian: russian, english: english} = a_film_in_two_languages()

      {:ok, _canonical} = Representative.represent(work.id, %{"aspect_ratio" => 1.33})
      {:ok, _described} = Representative.describe(english.id, %{"aspect_ratio" => 1.33})
      {:ok, _differs} = Representative.describe(russian.id, %{"aspect_ratio" => 2.35})

      assert %{expression: answered, by: :nearest, tied: []} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == english.id
    end

    test "and outranks what the principal prefers", %{principal: principal, profile: profile} do
      %{work: work, russian: russian, english: english} = a_film_in_two_languages()
      {:ok, _set} = Preferences.set(principal.id, "audio_language", "ru")

      {:ok, _canonical} = Representative.represent(work.id, %{"aspect_ratio" => 1.33})
      {:ok, _described} = Representative.describe(english.id, %{"aspect_ratio" => 1.33})
      {:ok, _differs} = Representative.describe(russian.id, %{"aspect_ratio" => 2.35})

      assert %{expression: answered, by: :nearest} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == english.id
    end
  end

  describe "what the principal prefers decides among the equally near" do
    test "the audio language range picks the expression named in it", %{
      principal: principal,
      profile: profile
    } do
      %{work: work, english: english} = a_film_in_two_languages()
      {:ok, _set} = Preferences.set(principal.id, "audio_language", "en")

      assert %{expression: answered, by: :preferred, tied: []} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == english.id
    end
  end

  describe "where nothing tells them apart, the first plays and the tie is said" do
    test "§8.6 a range nothing matches leaves the two tied", %{
      principal: principal,
      profile: profile
    } do
      %{work: work, russian: russian, english: english} = a_film_in_two_languages()
      {:ok, _set} = Preferences.set(principal.id, "audio_language", "ja")

      assert %{expression: answered, by: :tied, tied: tied} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == russian.id
      assert tied == [russian.id, english.id]
    end

    test "stating no language leaves the first by identifier, said to be tied", %{
      principal: principal,
      profile: profile
    } do
      %{work: work, russian: russian} = a_film_in_two_languages()

      assert %{expression: answered, by: :tied} =
               Selection.for_principal(work.id, principal.id, profile)

      assert answered.id == russian.id
    end

    test "the same work answers alike across calls", %{principal: principal, profile: profile} do
      %{work: work} = a_film_in_two_languages()

      first = Selection.for_principal(work.id, principal.id, profile)

      assert Selection.for_principal(work.id, principal.id, profile) == first
    end
  end
end
