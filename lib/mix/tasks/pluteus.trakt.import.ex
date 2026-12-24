defmodule Mix.Tasks.Pluteus.Trakt.Import do
  @shortdoc "Reads a Trakt export into a person's history, writing only with --record"

  @moduledoc "Usage: `mix pluteus.trakt.import DIRECTORY --username NAME [--record]`."

  use Mix.Task

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Trakt
  alias Pluteus.Trakt.Export

  @impl Mix.Task
  def run(args) do
    {options, [directory]} =
      OptionParser.parse!(args, strict: [username: :string, record: :boolean])

    username = Keyword.fetch!(options, :username)
    record? = Keyword.get(options, :record, false)

    Mix.Task.run("app.config")
    Logger.configure(level: :info)
    export = Export.read!(directory)

    {:ok, _result, _started} =
      Ecto.Migrator.with_repo(Repo, fn _repo ->
        principal = principal!(username)
        plan = Trakt.plan(principal.id, export)
        if record?, do: :ok = Trakt.record(principal.id, plan)
        Mix.shell().info(report(plan, record?))
      end)
  end

  defp principal!(username) do
    Repo.one!(
      from p in Principal,
        where: fragment("lower(?) = lower(?)", p.username, ^username) and is_nil(p.retired_at)
    )
  end

  @doc "What a plan adds and leaves out, as text."
  @spec report(Trakt.plan(), boolean()) :: String.t()
  def report(plan, recorded?) do
    episodes = plan.plays |> Enum.uniq_by(& &1.res_id) |> length()

    [
      if(recorded?, do: "Recorded", else: "Dry run"),
      "  #{length(plan.plays)} plays of #{episodes} titles",
      "  #{length(plan.paused)} paused titles",
      for(p <- plan.paused, do: "    #{said(p.subject)} at #{div(p.position_ms, 1000)}s"),
      "  #{length(plan.ratings)} ratings",
      for(r <- plan.ratings, do: "    #{said(r.subject)} #{r.rating} of 5"),
      "Added, by title",
      by_title(plan.plays),
      "Left out",
      for {{kind, reason}, entries} <- grouped(plan.left_out) do
        ["  #{length(entries)} #{kind} #{reason}", by_title(entries)]
      end
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  defp grouped(left_out) do
    left_out
    |> Enum.group_by(&{&1.kind, &1.reason})
    |> Enum.sort_by(fn {key, entries} -> {-length(entries), key} end)
  end

  defp by_title(entries) do
    entries
    |> Enum.frequencies_by(& &1.subject.title)
    |> Enum.sort_by(fn {title, count} -> {-count, title} end)
    |> Enum.map(fn {title, count} -> "    #{count}  #{title}" end)
  end

  defp said(%{type: :episode} = subject),
    do: "#{subject.title} #{subject.season}x#{subject.number}"

  defp said(subject), do: subject.title
end
