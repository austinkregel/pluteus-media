defmodule PluteusWeb.Notices do
  @moduledoc "The vendored third-party material and the corpora held, with their licences."

  alias Pluteus.Corpus
  alias Pluteus.Design.Faces
  alias Pluteus.Design.Icons
  alias Pluteus.Design.Schema
  alias Pluteus.Matching.Registry

  @heroicons_licence Path.join(Icons.root(), "LICENSE")
  @dtcg Path.join(Schema.root("2025.10"), "SOURCES.json")

  @external_resource @heroicons_licence
  @external_resource @dtcg

  @faces Enum.map(Faces.all(), fn face ->
           %{
             name: face.family,
             version: face.version,
             source: Faces.repository_url(face),
             vendored: "priv/fonts/#{Faces.file(face)}",
             what:
               "#{String.capitalize(Faces.role_name(face))} · weight and optical-size axes · " <>
                 "Latin subset",
             licence: File.read!(Faces.licence_path(face))
           }
         end)

  for face <- Faces.all() do
    @external_resource Faces.licence_path(face)
  end

  @notices [
    %{
      name: "Heroicons",
      version: Icons.version(),
      source: "https://github.com/tailwindlabs/heroicons",
      vendored: "priv/icons/heroicons",
      what: "Icons at 16, 20 and 24 pixels",
      licence: File.read!(@heroicons_licence)
    },
    %{
      name: "topbar",
      version: "3.0.0",
      source: "http://buunguyen.github.io/topbar",
      vendored: "assets/vendor/topbar.js",
      what: "Progress bar for live navigation",
      licence:
        "MIT License\n\nCopyright (c) 2024 Buu Nguyen\n\n" <>
          "Full text in the file's header comment"
    },
    %{
      name: "Design Tokens Format Module and Resolver Module",
      version: "2025.10",
      source: "https://www.designtokens.org/",
      vendored: "priv/design/schemas/dtcg/2025.10",
      what: "JSON Schemas for validating the design tokens",
      licence:
        "No licence, copyright or rights statement, in the schema files or at the URLs " <>
          "in their SOURCES.json"
    }
  ]

  @doc "Every vendored third party, with the notice its own files state."
  @spec all() :: [map()]
  def all, do: @faces ++ @notices

  @doc "Every corpus held, with its attribution and the date of its snapshot."
  @spec corpora() :: [map()]
  def corpora do
    for corpus <- Registry.corpora(), snapshot = Corpus.current(corpus) do
      corpus
      |> Registry.attribution!()
      |> Map.merge(%{key: corpus, name: Registry.name!(corpus), snapshot: snapshot.stated_on})
    end
  end
end
