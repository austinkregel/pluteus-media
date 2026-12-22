defmodule Pluteus.Changes do
  @moduledoc "The feed of catalog writes, and the subscriptions a socket relays."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Repo

  @pubsub Pluteus.PubSub

  @type entry :: %{number: pos_integer(), operation: String.t(), res: [Ecto.UUID.t()]}

  @doc "The catalog writes numbered after `after_number` and up to `through`, at most `limit` of them."
  @spec feed(non_neg_integer(), pos_integer(), non_neg_integer()) :: [entry()]
  def feed(after_number, limit, through) do
    Repo.all(
      from w in "catalog_writes",
        where: w.id > ^after_number and w.id <= ^through,
        order_by: w.id,
        limit: ^limit,
        select: %{
          number: w.id,
          operation: fragment("lower(?)", w.operation),
          res: type(w.res_ids, {:array, Ecto.UUID})
        }
    )
  end

  @doc "Runs `fun` with its catalog writes reaching no feed entry, and returns what it returns."
  @spec unrecorded((-> result)) :: result when result: term()
  def unrecorded(fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        set("purge")
        result = fun.()
        set("")
        result
      end)

    result
  end

  defp set(reason) do
    Repo.query!("SELECT set_config('pluteus.unrecorded', $1, true)", [reason])
    :ok
  end

  @doc "Subscribes the caller to `{:released, number}` whenever the feed advances."
  @spec subscribe_released() :: :ok
  def subscribe_released, do: Phoenix.PubSub.subscribe(@pubsub, "released")

  @spec broadcast_released(pos_integer()) :: :ok
  def broadcast_released(number),
    do: Phoenix.PubSub.broadcast(@pubsub, "released", {:released, number})

  @doc "Subscribes the caller to `{:consumption_changed, what}` when one principal's consumption changes."
  @spec subscribe_consumption(Ecto.UUID.t()) :: :ok
  def subscribe_consumption(principal_id),
    do: Phoenix.PubSub.subscribe(@pubsub, "consumption:" <> principal_id)

  @spec broadcast_consumption(Ecto.UUID.t(), String.t()) :: :ok
  def broadcast_consumption(principal_id, what),
    do:
      Phoenix.PubSub.broadcast(
        @pubsub,
        "consumption:" <> principal_id,
        {:consumption_changed, what}
      )
end
