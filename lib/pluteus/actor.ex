defmodule Pluteus.Actor do
  @moduledoc "The principal a transaction's catalog writes are attributed to."

  alias Pluteus.Repo

  @doc "Runs `fun` with its catalog writes attributed to `principal_id`."
  @spec as(Ecto.UUID.t(), (-> result)) :: result | {:error, term()} when result: term()
  def as(principal_id, fun) do
    case Repo.transaction(fn ->
           previous = current()
           set(principal_id)
           conclude(fun.(), previous)
         end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp conclude({:error, reason}, _previous), do: Repo.rollback(reason)

  defp conclude(result, previous) do
    set(previous || "")
    result
  end

  @doc "Attributes the rest of the current transaction's catalog writes to `principal_id`."
  @spec set(Ecto.UUID.t() | String.t()) :: :ok
  def set(principal_id) do
    Repo.query!("SELECT set_config('pluteus.actor', $1, true)", [principal_id])
    :ok
  end

  @spec current() :: String.t() | nil
  def current do
    case Repo.query!("SELECT current_setting('pluteus.actor', true)").rows do
      [[value]] when value in [nil, ""] -> nil
      [[value]] -> value
    end
  end
end
