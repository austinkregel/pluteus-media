defmodule Mix.Tasks.World.Vendor do
  @shortdoc "Vendors Natural Earth's land and lakes at the pinned release"

  @moduledoc """
  Downloads Natural Earth's 1:110m land and lakes at the release `Pluteus.Design.World`
  pins, and writes them under `priv/maps/natural-earth/` with a `SOURCES.json` recording
  each one's URL and SHA-256.

  Vendored rather than fetched when a map is drawn, because a map drawn by asking a
  server for the ground under a place tells that server where the place is; and rather
  than resolved by the build, because what is drawn should be in the tree a reader can
  see. Natural Earth is in the public domain, so no notice has to travel with it.

  Raising the release is editing `Pluteus.Design.World` and re-running this: the new
  outline and its digest arrive in one reviewable commit.

      docker compose run --rm app mix world.vendor
  """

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

    # A file that is not an outline would be drawn as land, or fail to compile the map
    # with nothing saying why; it is read as one here instead.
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
