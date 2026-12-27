defmodule Pluteus.Jobs.Presence do
  @moduledoc "A lock in the job queue's database, held for as long as this process of the deployment runs."

  alias Pluteus.Jobs.Repo

  @doc "A name for one run of the deployment, which no other run has."
  @spec run_name() :: String.t()
  def run_name do
    {:ok, host} = :inet.gethostname()
    "#{host}-#{Ecto.UUID.generate()}"
  end

  @doc false
  def child_spec(run_name),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [run_name]}}

  @doc "Holds the lock of the run `run_name` until the process stops."
  @spec start_link(String.t()) :: {:ok, pid()} | {:error, term()}
  def start_link(run_name) do
    Repo.config()
    |> Keyword.drop([:pool, :pool_size, :name, :telemetry_prefix, :otp_app])
    |> Keyword.merge(pool_size: 1, backoff_max: 5_000, after_connect: &hold(&1, run_name))
    |> Postgrex.start_link()
  end

  defp hold(connection, run_name),
    do:
      Postgrex.query!(connection, "SELECT pg_advisory_lock(hashtextextended($1, 0))", [run_name])

  @doc "Which of these runs hold no lock."
  @spec ended([String.t()]) :: [String.t()]
  def ended(run_names) do
    %{rows: rows} =
      Repo.query!(
        "SELECT run FROM unnest($1::text[]) AS run " <>
          "WHERE pg_try_advisory_xact_lock(hashtextextended(run, 0))",
        [run_names]
      )

    List.flatten(rows)
  end
end
