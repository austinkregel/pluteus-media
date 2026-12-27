defmodule PluteusWeb.Passes do
  @moduledoc "The names the settings page gives scheduled passes and queued work."

  alias Pluteus.Matching.Registry

  @named %{
    "Pluteus.Workers.AcquireFromInbox" => "Inbox",
    "Pluteus.Workers.AdoptFromLibrary" => "Library roots",
    "Pluteus.Workers.AdoptSighted" => "New library files",
    "Pluteus.Workers.RescueOrphans" => "Interrupted work",
    "Pluteus.Workers.IdentifyAcquisitions" => "Identify",
    "Pluteus.Workers.PlaceAcquisitions" => "Place",
    "Pluteus.Workers.NormalizeHoldings" => "Normalise",
    "Pluteus.Workers.ScheduleAnalysis" => "Analysis",
    "Pluteus.Workers.AnalyseInput" => "Analysis",
    "Pluteus.Workers.IndexSound" => "Sound index",
    "Pluteus.Workers.ResolveCredits" => "Credits",
    "Pluteus.Workers.FindStrayBytes" => "Stray files",
    "Pluteus.Workers.ScheduleVerification" => "Verification",
    "Pluteus.Workers.VerifyAsset" => "Verification",
    "Pluteus.Workers.PlayRecordings" => "Play-through",
    "Pluteus.Workers.EvictPresentationAssets" => "Image eviction",
    "Pluteus.Workers.GeneratePresentationAsset" => "Images",
    "Pluteus.Workers.PurgeExpired" => "Recycle bin",
    "Pluteus.Workers.DetectDuplicates" => "Duplicates",
    "Pluteus.Workers.FetchCorpusFile" => "Reference data download",
    "Pluteus.Workers.ImportCorpus" => "Reference data import",
    "Pluteus.Workers.KeyPositions" => "Photographs · key",
    "Pluteus.Workers.ResolvePositions" => "Photographs · resolve",
    "Pluteus.Workers.ApplyPositions" => "Photographs · apply",
    "Pluteus.Workers.KeyMusic" => "Music · key",
    "Pluteus.Workers.ResolveMusic" => "Music · resolve",
    "Pluteus.Workers.ApplyMusic" => "Music · apply",
    "Pluteus.Workers.KeyBooks" => "Books · key",
    "Pluteus.Workers.ResolveBooks" => "Books · resolve",
    "Pluteus.Workers.ApplyBooks" => "Books · apply",
    "Pluteus.Workers.KeyTelevision" => "Television · key",
    "Pluteus.Workers.ResolveTelevision" => "Television · resolve",
    "Pluteus.Workers.ApplyTelevision" => "Television · apply"
  }

  @doc "Every worker the page names."
  @spec named() :: [String.t()]
  def named, do: Map.keys(@named)

  @doc "The name of a scheduled pass or queued work, from its worker and arguments."
  @spec said(module() | String.t(), map()) :: String.t()
  def said(worker, args \\ %{})

  def said(Pluteus.Workers.AcquireCorpus, %{"corpus" => corpus}),
    do: "Reference data · " <> Registry.name!(corpus)

  def said(worker, _args) when is_atom(worker), do: said(inspect(worker), %{})

  def said(worker, _args) when is_binary(worker) do
    Map.get(@named, worker) || raise ArgumentError, "the settings page has no name for #{worker}"
  end
end
