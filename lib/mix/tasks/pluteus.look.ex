defmodule Mix.Tasks.Pluteus.Look do
  @shortdoc "Draws a surface in a browser and writes what it looks like"

  @moduledoc "Draws a path in a real browser and writes the picture, the document and the console."

  use Mix.Task

  alias Pluteus.Browser

  @requirements ["app.config"]

  @switches [
    at: :integer,
    tall: :integer,
    as: :string,
    far: :boolean,
    wait: :string,
    out: :string,
    url: :string
  ]

  @impl Mix.Task
  def run(argv) do
    {options, paths} = OptionParser.parse!(argv, strict: @switches)

    path =
      case paths do
        [path] -> path
        [] -> Mix.raise("name the path to look at, as in: mix pluteus.look /everything")
        many -> Mix.raise("one path at a time, not #{length(many)}: #{Enum.join(many, " ")}")
      end

    Application.ensure_all_started(:inets)
    Application.ensure_all_started(:ssl)

    origin = Keyword.get(options, :url, "http://proxy")
    width = Keyword.get(options, :at, 1280)
    height = Keyword.get(options, :tall, 900)
    into = Keyword.get(options, :out, "tmp/looks")

    browser =
      Browser.open(origin <> path,
        width: width,
        height: height,
        subject: options[:as],
        surface: if(options[:far], do: "far", else: "near")
      )

    try do
      if selector = options[:wait], do: Browser.await_element(browser, selector)

      write(browser, into, name(path, width))
    after
      Browser.close(browser)
    end
  end

  defp write(browser, into, name) do
    File.mkdir_p!(into)

    picture = Path.join(into, "#{name}.png")
    document = Path.join(into, "#{name}.html")

    File.write!(picture, Browser.picture(browser))
    File.write!(document, Browser.document(browser))

    Mix.shell().info("drawn   #{picture}")
    Mix.shell().info("read    #{document}")

    said = Browser.console(browser)

    if said == [] do
      Mix.shell().info("logged  nothing")
    else
      File.write!(Path.join(into, "#{name}.log"), Enum.join(said, "\n"))
      Mix.shell().info("logged  #{length(said)} message(s), in #{name}.log")
      for message <- said, do: Mix.shell().info("        #{message}")
    end

    case Browser.transport(browser) do
      nil -> Mix.shell().info("socket  none opened")
      transport -> Mix.shell().info("socket  #{transport}")
    end
  end

  defp name(path, width) do
    slug =
      path
      |> String.split(~r{[/?&=]}, trim: true)
      |> Enum.map_join("-", &String.slice(&1, 0, 24))

    if slug == "", do: "root-#{width}", else: "#{slug}-#{width}"
  end
end
