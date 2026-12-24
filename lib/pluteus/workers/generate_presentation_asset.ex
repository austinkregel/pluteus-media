defmodule Pluteus.Workers.GeneratePresentationAsset do
  @moduledoc "Generates one derivative for one subject."

  use Oban.Worker,
    queue: :presentation,
    max_attempts: 3,
    unique: [keys: [:subject_id, :profile, :ordinal], states: :incomplete, period: :infinity]

  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Registry

  @doc "Queues generation of one artefact, if it is not already queued."
  @spec queue(Ecto.UUID.t(), String.t(), non_neg_integer()) ::
          {:ok, Oban.Job.t()} | {:error, term()}
  def queue(subject_id, profile, ordinal \\ 0) do
    %{subject_id: subject_id, profile: profile, ordinal: ordinal}
    |> new()
    |> Oban.insert()
  end

  @doc "Queues the profiles generated at ingest for a subject that has just been placed."
  @spec queue_at_ingest(Ecto.UUID.t()) :: [String.t()]
  def queue_at_ingest(subject_id) do
    for profile <- Registry.generated_at_ingest(),
        {:ok, _job} = queue(subject_id, profile) do
      profile
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"subject_id" => subject_id, "profile" => profile} = args}) do
    case Generate.run(subject_id, profile, Map.get(args, "ordinal", 0)) do
      {:ok, _asset} ->
        :ok = Presentation.broadcast(subject_id)

      {:refused, reason} ->
        {:cancel, reason}

      {:error, kind, _detail} ->
        :ok = Presentation.broadcast(subject_id)
        {:cancel, kind}
    end
  end
end
