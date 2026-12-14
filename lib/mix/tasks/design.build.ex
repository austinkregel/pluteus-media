defmodule Mix.Tasks.Design.Build do
  @shortdoc "Generates the interface stylesheet from the design token file"

  @moduledoc """
  Writes `assets/css/tokens.css` from `priv/design`, in Annex A.10.1's three layers.

  It runs ahead of `tailwind` in `assets.build`. Tailwind's input imports the file it
  writes, which is under `assets/css/`, where Tailwind's watcher sees it change. Live
  reload watches the CSS Tailwind emits.

  Changing a *context* needs no rebuild. Semantic values are set on the document root
  (Annex A.10.1), so `data-density="compact"` reassigns the spacing scale in the browser.

      docker compose run --rm app mix design.build
  """

  use Mix.Task

  alias Pluteus.Design.Build

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")

    written = Build.write!()
    Mix.shell().info("Wrote #{Path.relative_to_cwd(written)}")
  end
end
