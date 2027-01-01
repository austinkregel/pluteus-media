defmodule PluteusWeb.Findings.Affected do
  @moduledoc "What a finding or a damaged file is about, as a link to its holding or where its file is."

  use PluteusWeb, :html

  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Affects
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Storage
  alias PluteusWeb.Members

  @typedoc "The name and address of each work a finding is about."
  @type holdings :: %{Ecto.UUID.t() => %{name: String.t(), at: String.t()}}

  @doc "The name and address of every holding among what is affected."
  @spec holdings([[Affects.affected()]], Profile.t()) :: holdings()
  def holdings(affected, %Profile{} = profile) do
    works = for held <- affected, {:holding, work} <- held, uniq: true, do: work
    names = Resolution.resolve_many(works, profile)
    categories = Entries.categories_of(works)

    Map.new(works, fn work ->
      {work,
       %{
         name: Map.fetch!(names, work).nomen_string,
         at: Members.path(%{work_id: work, category: categories[work]})
       }}
    end)
  end

  @doc "Where a file is kept, as its library and path."
  @spec kept(String.t()) :: String.t()
  def kept(location) do
    if Storage.library?(location) do
      {root, path} = Storage.library_name_and_path!(location)
      "#{root}/#{path}"
    else
      "storage/#{location}"
    end
  end

  @doc "What is affected, in words alone."
  @spec said(Affects.affected(), holdings()) :: String.t()
  def said({:holding, work}, holdings), do: Map.fetch!(holdings, work).name
  def said({:arrived, path}, _holdings), do: "Inbox/#{path}"
  def said({:in_library, root, path}, _holdings), do: "#{root}/#{path}"
  def said({:bytes, location}, _holdings), do: "storage/#{location}"
  def said({:corpus, corpus}, _holdings), do: Matching.name!(corpus)
  def said({:artist, id}, _holdings), do: "MusicBrainz artist #{id}"
  def said({:gone, _res}, _holdings), do: "No longer held"

  attr :id, :string, required: true
  attr :affected, :any, required: true
  attr :holdings, :map, required: true

  def affected(%{affected: {:holding, work}} = assigns) do
    assigns = assign(assigns, :holding, Map.fetch!(assigns.holdings, work))

    ~H"""
    <.link
      id={@id}
      navigate={@holding.at}
      dir="auto"
      class={[
        "inline-flex min-h-control-height min-w-0 max-w-full items-center text-body-sm text-on-surface-strong",
        "underline decoration-border-strong underline-offset-4"
      ]}
    >
      <span class="min-w-0 wrap-anywhere">{@holding.name}</span>
    </.link>
    """
  end

  def affected(%{affected: {kind, _where}} = assigns) when kind in [:arrived, :bytes],
    do: placed(assigns)

  def affected(%{affected: {:in_library, _root, _path}} = assigns), do: placed(assigns)

  def affected(assigns) do
    ~H"""
    <span id={@id} class="text-body-sm text-on-surface-strong">{said(@affected, @holdings)}</span>
    """
  end

  defp placed(assigns) do
    ~H"""
    <bdi id={@id} class="break-all font-mono text-data text-on-surface-strong">
      {said(@affected, @holdings)}
    </bdi>
    """
  end
end
