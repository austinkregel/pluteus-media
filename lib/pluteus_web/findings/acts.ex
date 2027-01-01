defmodule PluteusWeb.Findings.Acts do
  @moduledoc "What a person does to findings from a page, and how its outcome is said."

  use PluteusWeb, :verified_routes

  alias Pluteus.Findings
  alias Pluteus.Repo
  alias PluteusWeb.Performance.Figures

  @type act :: :seen | :play_through | :set_aside | :try_again | :reopen

  @typedoc "What was done, and where what it reached is opened, if anywhere."
  @type notice :: %{said: String.t(), at: String.t() | nil, opened: String.t() | nil}

  @by_name %{
    "seen" => :seen,
    "play_through" => :play_through,
    "set_aside" => :set_aside,
    "try_again" => :try_again,
    "reopen" => :reopen
  }

  @doc "The act a page names."
  @spec named!(String.t()) :: act()
  def named!(name), do: Map.fetch!(@by_name, name)

  @doc "Does an act to every target, all or none, and counts the findings it reached."
  @spec done(act(), [Findings.target()], Ecto.UUID.t(), keyword()) :: non_neg_integer()
  def done(act, targets, principal_id, opts \\ []) do
    {:ok, count} =
      Repo.transaction(fn -> Enum.sum_by(targets, &reached(act, &1, principal_id, opts)) end)

    count
  end

  defp reached(:set_aside, target, principal_id, opts),
    do: Findings.set_aside(target, principal_id, opts)

  defp reached(:reopen, target, principal_id, opts),
    do: Findings.reopen(target, principal_id, opts)

  defp reached(act, target, principal_id, opts) when act in [:seen, :play_through, :try_again],
    do: Findings.try_again(target, principal_id, opts)

  @doc "Why work carried out beside the page stopped."
  @spec failure(term()) :: String.t()
  def failure({error, _stacktrace}) when is_exception(error), do: Exception.message(error)
  def failure(reason), do: Exception.format_exit(reason)

  @doc "What an act did, or that nothing was left for it to do."
  @spec said(act(), non_neg_integer()) :: {:ok, notice()} | {:error, String.t()}
  def said(:reopen, 0), do: {:error, "Already reopened"}
  def said(_act, 0), do: {:error, none_left()}
  def said(act, count), do: {:ok, notice(act, counted(act, count))}

  @doc "How many findings an act reached, and what it did to them."
  @spec counted(act(), pos_integer()) :: String.t()
  def counted(act, count), do: "#{Figures.count(count)} #{done_to(act)}"

  defp done_to(:set_aside), do: "set aside"
  defp done_to(:reopen), do: "reopened"
  defp done_to(:seen), do: "seen"
  defp done_to(:play_through), do: "waiting to play through"
  defp done_to(:try_again), do: "to be tried again"

  @doc "What is said where nothing is left to act on."
  @spec none_left() :: String.t()
  def none_left, do: "Already decided"

  @doc "What an act did, and where what it set aside is opened."
  @spec notice(act(), String.t()) :: notice()
  def notice(:set_aside, said),
    do: %{said: said, at: ~p"/findings/set-aside", opened: "View set aside"}

  def notice(_act, said), do: %{said: said, at: nil, opened: nil}
end
