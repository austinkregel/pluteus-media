defmodule PluteusWeb.Passes do
  @moduledoc "The names Settings gives scheduled passes and queued work, and the group each is shown in."

  alias Pluteus.Matching.Registry

  @matching [
    {"Photographs", "photograph", ~w(KeyPositions ResolvePositions ApplyPositions)},
    {"Music", "album", ~w(KeyMusic ResolveMusic ApplyMusic)},
    {"Books", "ebook", ~w(KeyBooks ResolveBooks ApplyBooks)},
    {"Television", "television_episode", ~w(KeyTelevision ResolveTelevision ApplyTelevision)}
  ]

  @steps ~w(Key Resolve Apply)

  @groups [
    intake: [
      {"AcquireFromInbox", "Inbox"},
      {"AdoptFromLibrary", "Library roots"},
      {"AdoptSighted", "New library files"},
      {"IdentifyAcquisitions", "Identify"},
      {"PlaceAcquisitions", "Place"},
      {"SayKinds", "Undecided files"},
      {"NormalizeHoldings", "Normalise"},
      {"RescueOrphans", "Interrupted work"}
    ],
    analysis: [
      {"ScheduleAnalysis", "Analysis"},
      {"AnalyseInput", "Analysis"},
      {"IndexSound", "Sound index"},
      {"PlayRecordings", "Play-through"},
      {"ResolveCredits", "Credits"}
    ],
    upkeep: [
      {"ScheduleVerification", "Verification"},
      {"VerifyAsset", "Verification"},
      {"DetectDuplicates", "Duplicates"},
      {"EvictPresentationAssets", "Image eviction"},
      {"GeneratePresentationAsset", "Images"},
      {"FindStrayBytes", "Stray files"},
      {"PurgeExpired", "Recycle bin"}
    ],
    matching:
      for {kind, _category, workers} <- @matching,
          {worker, step} <- Enum.zip(workers, @steps) do
        {worker, "#{kind} · #{String.downcase(step)}"}
      end,
    reference: [
      {"FetchCorpusFile", "Reference data download"},
      {"ImportCorpus", "Reference data import"}
    ]
  ]

  @corpora "Pluteus.Workers.AcquireCorpus"

  @named (for {_group, members} <- @groups, {worker, name} <- members, into: %{} do
            {"Pluteus.Workers." <> worker, name}
          end)

  @grouped (for {group, members} <- @groups, {worker, _name} <- members, into: %{} do
              {"Pluteus.Workers." <> worker, group}
            end)
           |> Map.put(@corpora, :reference)

  @order for({_group, members} <- @groups, {_worker, name} <- members, do: name)
         |> Enum.uniq()
         |> Enum.with_index()
         |> Map.new()

  @type group :: :intake | :analysis | :upkeep | :matching | :reference

  @typedoc "A scheduled pass, the work of the same name it queues, or both."
  @type job :: %{
          name: String.t(),
          slug: String.t(),
          group: group(),
          pass: Pluteus.Operations.pass() | nil,
          work: map() | nil
        }

  @doc "Every worker the page names."
  @spec named() :: [String.t()]
  def named, do: Map.keys(@named)

  @doc "Each kind of thing matched, the category it is drawn as, and the name of each of its steps."
  @spec matching() :: [
          %{name: String.t(), category: String.t(), steps: [{String.t(), String.t()}]}
        ]
  def matching do
    for {kind, category, _workers} <- @matching do
      steps = for step <- @steps, do: {step, "#{kind} · #{String.downcase(step)}"}
      %{name: kind, category: category, steps: steps}
    end
  end

  @doc "The name of a scheduled pass or queued work, from its worker and arguments."
  @spec said(module() | String.t(), map()) :: String.t()
  def said(worker, args \\ %{})

  def said(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus}),
    do: "Reference data · " <> Registry.name!(corpus)

  def said(worker, _args) when is_atom(worker), do: said(inspect(worker), %{})

  def said(worker, _args) when is_binary(worker) do
    Map.get(@named, worker) || raise ArgumentError, "the settings page has no name for #{worker}"
  end

  @doc "A name as an address carries it."
  @spec slug(String.t()) :: String.t()
  def slug(name),
    do: name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-")

  @doc "The workers with the name an address carries."
  @spec workers_at(String.t()) :: [String.t()]
  def workers_at(slug), do: for({worker, name} <- @named, slug(name) == slug, do: worker)

  @doc "Scheduled passes and queued work as one entry for each name, in the order they are shown."
  @spec jobs([Pluteus.Operations.pass()], [map()]) :: [job()]
  def jobs(passes, queues) do
    queued = Map.new(queues, &{said(&1.worker), &1})

    scheduled =
      for pass <- passes do
        name = said(pass.worker, pass.args)
        job(name, inspect(pass.worker), pass, queued[name])
      end

    names = MapSet.new(scheduled, & &1.name)

    alone =
      for {name, work} <- queued, name not in names, do: job(name, work.worker, nil, work)

    Enum.sort_by(scheduled ++ alone, &{Map.get(@order, &1.name, -1), &1.name})
  end

  defp job(name, worker, pass, work) do
    %{
      name: name,
      slug: slug(name),
      group: Map.fetch!(@grouped, worker),
      pass: pass,
      work: work
    }
  end
end
