defmodule Mix.Tasks.Pluteus.Rebuild do
  @shortdoc "Places every acquisition again under the current rules, changing nothing without --rebuild"

  @moduledoc "Usage: `mix pluteus.rebuild [--rebuild]`, with the app stopped."

  use Mix.Task

  alias Pluteus.Rebuild

  @impl Mix.Task
  def run(args) do
    {options, []} = OptionParser.parse!(args, strict: [rebuild: :boolean])

    Mix.Task.run("app.config")
    oban = Application.fetch_env!(:pluteus, Oban)
    Application.put_env(:pluteus, Oban, Keyword.put(oban, :testing, :manual))
    Mix.Task.run("app.start")
    Logger.configure(level: :info)

    if Keyword.get(options, :rebuild, false) do
      plan = Rebuild.clear!()
      Mix.shell().info(report(plan, "Cleared"))
      states = Rebuild.place_all!()
      unstarred = Rebuild.restar!(plan.stars)
      Mix.shell().info(outcome(states, plan.stars, unstarred))
    else
      Mix.shell().info(report(Rebuild.plan(), "Dry run"))
    end
  end

  @doc "What a plan removes, resets, carries and cancels, as text."
  @spec report(Rebuild.plan(), String.t()) :: String.t()
  def report(plan, heading) do
    [
      heading,
      "Rows removed",
      for({table, count} <- plan.tables, count > 0, do: "  #{count}  #{table}"),
      "Acquisitions",
      "  #{plan.reset.library} library files read again",
      "  #{plan.reset.inbox} inbox files read again",
      "  #{plan.purged} purged, removed",
      "  #{plan.recycled} recycled, removed with their bytes",
      "Files deleted from primary storage",
      "  #{length(plan.files)}",
      "Stars",
      for(
        s <- plan.stars,
        do: "  #{s.kind} #{s.res_id} by #{s.principal_id}: #{inspect(s.keys)}"
      ),
      "Decisions made by a person, to make again",
      for(d <- plan.decisions, do: "  #{d.decision} (#{d.signal}): #{d.left} · #{d.right}"),
      "Unfinished jobs cancelled",
      "  #{plan.jobs}"
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end

  @doc "Where every acquisition stands after placement, and the stars that found no artist."
  @spec outcome(%{atom() => non_neg_integer()}, [map()], [map()]) :: String.t()
  def outcome(states, stars, unstarred) do
    [
      "Acquisitions",
      for({state, count} <- Enum.sort(states), do: "  #{count}  #{state}"),
      "Stars",
      "  #{length(stars) - length(unstarred)} of #{length(stars)} carried",
      for(s <- unstarred, do: "  no artist for #{inspect(s.keys)}")
    ]
    |> List.flatten()
    |> Enum.join("\n")
  end
end
