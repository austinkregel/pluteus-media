defmodule Pluteus.Workers.GeneratePresentationAsset do
  @moduledoc """
  Generates one derivative for one subject ([spec-10] §11.6).

  `Pluteus.Presentation.Asset` has no state column. The job is unique on subject,
  profile and ordinal while incomplete, so two requests for one artefact queue one job.

  A refusal cancels; it is not retried.

  A failure cancels too, once its finding is recorded. The finding holds the artefact
  back until a person clears it or the tool's version changes (spec-04 §9).
  """

  use Oban.Worker,
    queue: :presentation,
    max_attempts: 3,
    unique: [keys: [:subject_id, :profile, :ordinal], states: :incomplete, period: :infinity]

  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Registry

  @doc """
  Queues generation of one artefact, if it is not already queued.
  """
  @spec queue(Ecto.UUID.t(), String.t(), non_neg_integer()) ::
          {:ok, Oban.Job.t()} | {:error, term()}
  def queue(subject_id, profile, ordinal \\ 0) do
    %{subject_id: subject_id, profile: profile, ordinal: ordinal}
    |> new()
    |> Oban.insert()
  end

  @doc """
  Queues the profiles §20 generates at ingest for a subject that has just been placed.

  The profiles are those the registry names as generated at ingest (§11.6). A profile
  that does not apply to the subject is queued and cancels itself.
  """
  @spec queue_at_ingest(Ecto.UUID.t()) :: [String.t()]
  def queue_at_ingest(subject_id) do
    for profile <- Registry.generated_at_ingest(),
        {:ok, _job} = queue(subject_id, profile) do
      profile
    end
  end

  # A surface showing the subject is told when an attempt ends either way: made, its
  # picture is drawn; failed, it is marked as a tool having tried. A refusal changes
  # nothing a surface shows.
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
