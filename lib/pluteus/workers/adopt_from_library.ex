defmodule Pluteus.Workers.AdoptFromLibrary do
  @moduledoc "Adoption over every configured library root, a pass at a time until none has a file waiting."

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 1,
    unique: [states: :incomplete, period: :infinity]

  alias Pluteus.Ingest
  alias Pluteus.Library.Adopt

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    walked = Map.values(Adopt.pass())

    cond do
      Enum.any?(walked, &deferred?/1) -> {:snooze, 1}
      Enum.any?(walked, &(&1.first_seen > 0)) -> {:snooze, max(settle_seconds(), 1)}
      true -> :ok
    end
  end

  defp deferred?(%{files: files}) do
    Enum.any?(files, fn {_path, outcome} -> outcome in [:deferred, {:replaced, :deferred}] end)
  end

  defp settle_seconds,
    do: :pluteus |> Application.fetch_env!(Ingest) |> Keyword.fetch!(:settle_seconds)
end
