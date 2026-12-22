defmodule Mix.Tasks.Icons.Vendor do
  @shortdoc "Vendors the Heroicons drawings the interface names into priv"

  @moduledoc "Vendors the Heroicons drawings the interface names into `priv/icons/heroicons/`."

  use Mix.Task

  alias Pluteus.Design.Icons

  @agent ~c"pluteus-icons-vendor/0.1"

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _started} = Application.ensure_all_started([:inets, :ssl])

    base = "https://raw.githubusercontent.com/tailwindlabs/heroicons/v#{Icons.version()}/"

    File.rm_rf!(Icons.root())
    File.mkdir_p!(Icons.root())

    licence = fetch!(base, "LICENSE")
    drawings = Enum.map(Icons.drawings(), &fetch_drawing!(base, &1))

    manifest = %{
      "tag" => "v#{Icons.version()}",
      "base" => base,
      "licence" => "MIT, Copyright (c) Tailwind Labs, Inc.",
      "inventory" => Icons.inventory(),
      "grids" => Icons.bands() |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.sort(),
      "files" => Enum.sort_by([licence | drawings], & &1["path"])
    }

    File.write!(
      Path.join(Icons.root(), "SOURCES.json"),
      [Jason.encode_to_iodata!(manifest, pretty: true), "\n"]
    )

    Mix.shell().info(
      "Vendored #{length(drawings)} drawings of " <>
        "#{length(Icons.inventory())} glyphs into #{Icons.root()}"
    )
  end

  defp fetch_drawing!(base, {_name, target, grid}) do
    glyph = Path.basename(target, ".svg")
    fetch!(base, "optimized/#{grid}/#{glyph}.svg", grid)
  end

  defp fetch!(base, path, grid \\ nil) do
    url = base <> path
    target = Path.join(Icons.root(), String.replace_prefix(path, "optimized/", ""))

    File.mkdir_p!(Path.dirname(target))
    download!(url, target)
    body = File.read!(target)

    if grid, do: drawn_as!(body, grid, path)
    Mix.shell().info("  #{path}")

    %{
      "path" => Path.relative_to(target, Icons.root()),
      "url" => url,
      "sha256" => sha256(body)
    }
  end

  defp drawn_as!(body, grid, path) do
    {view_box, paint} = Map.fetch!(Icons.paint(), grid)
    [opening | _rest] = String.split(body, ">", parts: 2)
    expected = [{"viewBox", view_box} | paint]

    for {attribute, value} <- expected do
      unless String.contains?(opening, ~s(#{attribute}="#{value}")) do
        Mix.raise(
          "#{path} is not drawn as A.8.1 says #{grid} is: " <>
            ~s(it lacks #{attribute}="#{value}")
        )
      end
    end
  end

  defp download!(url, destination) do
    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 4,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    request = {String.to_charlist(url), [{~c"user-agent", @agent}]}

    case :httpc.request(:get, request, [ssl: ssl, autoredirect: true],
           stream: String.to_charlist(destination)
         ) do
      {:ok, :saved_to_file} ->
        :ok

      {:ok, {{_version, status, _reason}, _headers, _body}} ->
        Mix.raise("#{url} answered #{status}")

      {:error, reason} ->
        Mix.raise("#{url} could not be fetched: #{inspect(reason)}")
    end
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
end
