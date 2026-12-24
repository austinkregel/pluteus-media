defmodule Mix.Tasks.World.Vendor do
  @shortdoc "Vendors Natural Earth's land and lakes at the pinned release"

  @moduledoc "Vendors Natural Earth's land and lakes at the pinned release."

  use Mix.Task

  alias Pluteus.Design.World

  @agent ~c"pluteus-world-vendor/0.1"

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _started} = Application.ensure_all_started([:inets, :ssl])

    base = "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v#{World.version()}/"

    File.rm_rf!(World.root())
    File.mkdir_p!(World.root())

    files = Enum.map(World.files(), &fetch!(base, &1))

    manifest = %{
      "release" => "v#{World.version()}",
      "licence" => "Public domain (Natural Earth)",
      "files" => files
    }

    File.write!(
      Path.join(World.root(), "SOURCES.json"),
      [Jason.encode_to_iodata!(manifest, pretty: true), "\n"]
    )

    Mix.shell().info("Vendored #{Enum.join(World.files(), " and ")} into #{World.root()}")
  end

  defp fetch!(base, file) do
    url = base <> "geojson/" <> file
    target = Path.join(World.root(), file)

    download!(url, target)

    %{"type" => "FeatureCollection", "features" => [_ | _]} =
      target |> File.read!() |> Jason.decode!()

    %{"path" => file, "url" => url, "sha256" => sha256(File.read!(target))}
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
