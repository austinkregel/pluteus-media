defmodule PluteusWeb.Findings.Acts do
  @moduledoc "What a person does to findings from a page, and how its outcome is said."

  alias Pluteus.Findings
  alias Pluteus.Repo
  alias PluteusWeb.Performance.Figures

  @type act :: :seen | :play_through | :set_aside | :try_again | :reopen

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
  @spec said(act(), non_neg_integer()) :: {:ok, String.t()} | {:error, String.t()}
  def said(:reopen, 0), do: {:error, "Already reopened"}
  def said(_act, 0), do: {:error, "Already decided"}
  def said(:set_aside, count), do: {:ok, "#{Figures.count(count)} set aside"}
  def said(:reopen, count), do: {:ok, "#{Figures.count(count)} reopened"}
  def said(:seen, count), do: {:ok, "#{Figures.count(count)} seen"}
  def said(:play_through, count), do: {:ok, "#{Figures.count(count)} waiting to play through"}
  def said(:try_again, count), do: {:ok, "#{Figures.count(count)} to be tried again"}
end
