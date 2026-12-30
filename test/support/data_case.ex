defmodule Pluteus.DataCase do
  @moduledoc "Case template for tests that touch the database, each in a rolled-back sandbox."

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      alias Pluteus.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Pluteus.DataCase
    end
  end

  setup tags do
    {:ok, Pluteus.DataCase.setup_sandbox(tags)}
  end

  @doc "Checks out a sandboxed connection to every repo, attributing writes to a member unless `:no_actor`."
  def setup_sandbox(tags) do
    owners =
      for repo <- [Pluteus.Repo, Pluteus.Jobs.Repo, Pluteus.Corpus.Repo],
          do: Sandbox.start_owner!(repo, shared: not tags[:async])

    on_exit(fn -> Enum.each(owners, &Sandbox.stop_owner/1) end)

    if tags[:no_actor], do: [], else: [actor: act_as_member()]
  end

  defp act_as_member do
    {:ok, member} = Pluteus.Principals.create_principal(%{role: "member"})
    :ok = Pluteus.Actor.set(member.id)
    member
  end

  @doc "Leaves the test's database with no System principal."
  @spec without_the_system_principal!() :: :ok
  def without_the_system_principal! do
    Pluteus.Principals.system!()
    |> Ecto.Changeset.change(role: "member")
    |> Pluteus.Repo.update!()

    :ok
  end

  @doc "Every repo query run during the work, in the order it ran."
  @spec queries_during((-> any())) :: [String.t()]
  def queries_during(work), do: work |> asked_during() |> Enum.map(& &1.query)

  @doc "How many rows the repo's queries returned or changed during the work."
  @spec rows_during((-> any())) :: non_neg_integer()
  def rows_during(work) do
    work
    |> asked_during()
    |> Enum.sum_by(fn %{result: {:ok, %{num_rows: rows}}} -> rows end)
  end

  defp asked_during(work) do
    handler = "queries-#{System.unique_integer([:positive])}"
    collector = self()

    :telemetry.attach(
      handler,
      [:pluteus, :repo, :query],
      fn _event, _measurements, metadata, pid ->
        send(pid, {handler, Map.take(metadata, [:query, :result])})
      end,
      collector
    )

    try do
      work.()
    after
      :telemetry.detach(handler)
    end

    drain(handler, [])
  end

  defp drain(handler, seen) do
    receive do
      {^handler, asked} -> drain(handler, [asked | seen])
    after
      0 -> Enum.reverse(seen)
    end
  end

  @doc "Changeset errors as a map of messages, keyed by field."
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
