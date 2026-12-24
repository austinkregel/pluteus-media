defmodule Pluteus.CatalogFixtures do
  @moduledoc "Catalogue entries drawn from LRM's worked examples."

  alias Pluteus.Catalog

  @doc "A person under two bibliographic identities, each with its own ISNI."
  def agatha_christie! do
    {:ok, person} = Catalog.create_res(%{kind: :person})

    detective =
      nomen!(person.id, %{
        nomen_string: "Christie, Agatha, 1890-1976",
        scheme: "lc-naco",
        language: "en",
        script: "Latn",
        context_of_use: "detective fiction"
      })

    romance =
      nomen!(person.id, %{
        nomen_string: "Westmacott, Mary, 1890-1976",
        scheme: "lc-naco",
        language: "en",
        script: "Latn",
        context_of_use: "romance novels"
      })

    detective_isni =
      nomen!(person.id, %{
        nomen_string: "0000000121022127",
        scheme: "isni",
        context_of_use: "detective fiction"
      })

    romance_isni =
      nomen!(person.id, %{
        nomen_string: "0000000366130900",
        scheme: "isni",
        context_of_use: "romance novels"
      })

    %{
      person: person,
      detective: detective,
      romance: romance,
      detective_isni: detective_isni,
      romance_isni: romance_isni
    }
  end

  @doc "A name in Cyrillic and the Latin transliteration derived from it."
  def anna_pavlova! do
    {:ok, person} = Catalog.create_res(%{kind: :person})

    cyrillic =
      nomen!(person.id, %{
        nomen_string: "Анна Павловна Павлова",
        language: "ru",
        script: "Cyrl"
      })

    latin =
      nomen!(person.id, %{
        nomen_string: "Anna Pavlovna Pavlova",
        language: "ru",
        script: "Latn",
        script_conversion: "ISO 9",
        derived_from_id: cyrillic.id
      })

    %{person: person, cyrillic: cyrillic, latin: latin}
  end

  @doc "One day written in three calendars, as nomens of a time-span."
  def first_march_2015! do
    {:ok, time_span} = Catalog.create_res(%{kind: :time_span})

    %{
      time_span: time_span,
      gregorian_en:
        nomen!(time_span.id, %{
          nomen_string: "March 1, 2015",
          scheme: "gregorian",
          language: "en"
        }),
      gregorian_it:
        nomen!(time_span.id, %{
          nomen_string: "1 marzo 2015",
          scheme: "gregorian",
          language: "it"
        }),
      hebrew:
        nomen!(time_span.id, %{
          nomen_string: "10 Adar 5775",
          scheme: "hebrew",
          language: "he"
        }),
      indian_civil:
        nomen!(time_span.id, %{
          nomen_string: "1936 Phalguna 10",
          scheme: "indian-civil",
          language: "hi"
        })
    }
  end

  @doc "One organisation named in four languages."
  def united_nations! do
    {:ok, agent} = Catalog.create_res(%{kind: :collective_agent})

    names =
      Map.new(
        [
          {"en", "United Nations"},
          {"fr", "Nations Unies"},
          {"it", "Nazioni Unite"},
          {"de", "Vereinigte Nationen"}
        ],
        fn {language, string} ->
          {language, nomen!(agent.id, %{nomen_string: string, language: language})}
        end
      )

    %{agent: agent, names: names}
  end

  @doc "A kin term in the household's vocabulary, and one person's variant on it."
  def kin_term! do
    {:ok, grandmother} = Catalog.create_res(%{kind: :person})
    {:ok, child} = Catalog.create_res(%{kind: :person})

    %{
      grandmother: grandmother,
      child: child,
      household:
        nomen!(grandmother.id, %{
          nomen_string: "Amma",
          language: nil,
          context_of_use: "maternal grandmother"
        }),
      childs_own:
        nomen!(grandmother.id, %{
          nomen_string: "Amma-ji",
          language: nil,
          assigner_id: child.id,
          context_of_use: "maternal grandmother"
        })
    }
  end

  @doc "A work titled Anatomy of the human body."
  def work! do
    {:ok, %{work: work}} = Catalog.create_work("Anatomy of the human body")
    work
  end

  @doc "Attaches a nomen to a res, returning the nomen."
  def nomen!(res_id, attrs) do
    {:ok, nomen} = Catalog.create_nomen(Map.put(attrs, :res_id, res_id))
    nomen
  end
end
