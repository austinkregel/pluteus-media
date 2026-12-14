defmodule Mix.Tasks.Dev.Ready do
  @shortdoc "Checks that the running server's own build and database are current"

  @moduledoc """
  Compiles the development build and reports any migration its database has not run.

  `mix test` compiles `MIX_ENV=test` and the `test` alias migrates the test database, so
  it does not check the development build or the development database.

  A module in `_build/dev` compiled against an older version of another one warns on the
  next incremental compile, and `warnings_as_errors` turns that warning into a failure.
  The server recompiles per request, so the failure answers every page with a 500.

  A migration that has not run against the development database makes every request
  answer 503.

  Nothing here writes. A pending migration is reported, not run.
  """

  use Mix.Task

  alias Pluteus.Storage.Mount

  @requirements []

  @impl Mix.Task
  def run(_args) do
    if Mix.env() == :dev, do: here(), else: in_dev()
  end

  # Runs `mix dev.ready` in a child process with `MIX_ENV=dev`. The child's output is the
  # report, and its status is this task's status.
  defp in_dev do
    {_output, status} =
      System.cmd("mix", ["dev.ready"],
        env: [{"MIX_ENV", "dev"}],
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    if status != 0, do: exit({:shutdown, status})
  end

  defp here do
    Mix.Task.run("compile", ["--warnings-as-errors"])
    Mix.Task.run("app.config")

    marked!()

    case pending() do
      [] ->
        Mix.shell().info("the development build and database are current")

      versions ->
        Mix.raise("""
        the development database has not run #{length(versions)} migration(s):

        #{Enum.map_join(versions, "\n", &"  #{&1}")}

        Every request answers 503 until it does. Run them with:

            docker compose exec app mix ecto.migrate
        """)
    end
  end

  # The node does not start under a root that lacks its sentinel file.
  defp marked! do
    unmarked =
      for {name, root} <- Mount.roots(),
          not File.regular?(Path.join(root, Mount.sentinel())),
          do: "  #{name} at #{root}"

    if unmarked != [] do
      Mix.raise("""
      the development build will not start; #{length(unmarked)} root(s) carry no \
      #{Mount.sentinel()}:

      #{Enum.join(unmarked, "\n")}

      These are directories this tree owns rather than volumes it mounts. Mark them with:

          docker compose run --rm app mix pluteus.mount.mark
      """)
    end
  end

  # Checks the migrations of every repo the deployment configures.
  defp pending do
    for repo <- Application.fetch_env!(:pluteus, :ecto_repos),
        version <- pending_for(repo),
        do: version
  end

  defp pending_for(repo) do
    {:ok, versions, _started} =
      Ecto.Migrator.with_repo(repo, fn started ->
        for {:down, version, name} <- Ecto.Migrator.migrations(started),
            do: "#{inspect(repo)} #{version}_#{name}"
      end)

    versions
  end
end
