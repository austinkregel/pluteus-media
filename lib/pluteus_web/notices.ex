defmodule PluteusWeb.Notices do
  @moduledoc "The vendored third-party material and the corpora held, with their licences."

  alias Pluteus.Corpus
  alias Pluteus.Design.Faces
  alias Pluteus.Design.Icons
  alias Pluteus.Matching.Registry

  @heroicons_licence Path.join(Icons.root(), "LICENSE")

  @external_resource @heroicons_licence

  @topbar_licence """
  MIT License

  Copyright (c) 2024 Buu Nguyen

  Permission is hereby granted, free of charge, to any person obtaining a copy
  of this software and associated documentation files (the "Software"), to deal
  in the Software without restriction, including without limitation the rights
  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
  copies of the Software, and to permit persons to whom the Software is
  furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in all
  copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
  SOFTWARE.
  """

  @faces Enum.map(Faces.all(), fn face ->
           %{
             name: face.family,
             version: face.version,
             source: Faces.repository_url(face),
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
      what: "Icons at 16, 20 and 24 pixels",
      licence: File.read!(@heroicons_licence)
    },
    %{
      name: "topbar",
      version: "3.0.0",
      source: "http://buunguyen.github.io/topbar",
      what: "Progress bar for live navigation",
      licence: @topbar_licence
    },
    %{
      name: "Design Tokens Format Module and Resolver Module",
      version: "2025.10",
      source: "https://www.designtokens.org/",
      what: nil,
      licence: "No licence stated"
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
