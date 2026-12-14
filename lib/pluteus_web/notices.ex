defmodule PluteusWeb.Notices do
  @moduledoc """
  The third-party material vendored into this repository, and what each one's licence
  obliges; and the published data the household holds a copy of, credited as its terms
  oblige.

  Required by [spec-10] Annex A.8.1 and [spec-05] §6.4. Only vendored material is listed:
  a dependency the build fetches carries its licence in its own package. Each licence is
  read at compile time from the file that states it, and a source that states none is
  recorded as stating none.
  """

  alias Pluteus.Corpus
  alias Pluteus.Design.Faces
  alias Pluteus.Design.Icons
  alias Pluteus.Design.Schema
  alias Pluteus.Matching.Registry

  @heroicons_licence Path.join(Icons.root(), "LICENSE")
  @dtcg Path.join(Schema.root("2025.10"), "SOURCES.json")

  @external_resource @heroicons_licence
  @external_resource @dtcg

  # A.3.5's faces, composed from the one list that pins them rather than described a
  # second time here. A face added or moved to another upstream version appears with
  # that version, because nothing in this entry is typed.
  @faces Enum.map(Faces.all(), fn face ->
           %{
             name: face.family,
             version: face.version,
             source: Faces.repository_url(face),
             vendored: "priv/fonts/#{Faces.file(face)}",
             what:
               "The #{Faces.role_name(face)}, instanced to the weight and optical-size axes " <>
                 "and subsetted to Latin.",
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
      what: "The icons, at 16, 20 and 24 pixels.",
      licence: File.read!(@heroicons_licence)
    },
    %{
      name: "topbar",
      version: "3.0.0",
      source: "http://buunguyen.github.io/topbar",
      vendored: "assets/vendor/topbar.js",
      what: "The progress bar shown during a live navigation.",
      licence:
        "MIT License\n\nCopyright (c) 2024 Buu Nguyen\n\n" <>
          "The file carries its licence and copyright as a header comment; the full " <>
          "MIT text is the same as the one above."
    },
    %{
      name: "Design Tokens Format Module and Resolver Module",
      version: "2025.10",
      source: "https://www.designtokens.org/",
      vendored: "priv/design/schemas/dtcg/2025.10",
      what: "The JSON Schemas the design tokens are validated against.",
      licence:
        "The published schema files carry no licence, copyright or rights statement, " <>
          "and none accompanied them at the URLs recorded in their SOURCES.json."
    }
  ]

  @doc """
  Every vendored third party, with the notice its own files state.
  """
  @spec all() :: [map()]
  def all, do: @faces ++ @notices

  @doc """
  Every corpus the household holds a snapshot of, credited as its terms oblige
  ([spec-05] §6.4).

  A corpus is data the deployment fetched rather than material committed here, so it is
  listed once a snapshot of it is held and not before, with the date of the snapshot the
  household reads. One held whose registry entry states no attribution raises rather
  than going uncredited. Each carries the registry's key for it, which is what an element
  naming it is identified by: a publisher's name for its data may hold a space.
  """
  @spec corpora() :: [map()]
  def corpora do
    for corpus <- Registry.corpora(), snapshot = Corpus.current(corpus) do
      corpus
      |> Registry.attribution!()
      |> Map.merge(%{key: corpus, name: Registry.name!(corpus), snapshot: snapshot.stated_on})
    end
  end
end
