defmodule Mix.Tasks.Design.Vendor do
  @shortdoc "Vendors the Design Tokens Format Module's JSON Schema tree into priv"

  @moduledoc "Vendors the Design Tokens Format JSON Schema tree into `priv`."

  use Mix.Task

  alias Pluteus.Design.Schema

  @format_version "2025.10"
  @base "https://www.designtokens.org/schemas/#{@format_version}/"
  @agent ~c"pluteus-design-vendor/0.1"

  @entries %{"format" => "format.json", "resolver" => "resolver.json"}

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _started} = Application.ensure_all_started([:inets, :ssl])

    root = Schema.root(@format_version)
    File.rm_rf!(root)
    File.mkdir_p!(root)

    vendored = Enum.map(Map.values(@entries), &fetch!(&1, root))

    manifest = %{
      "format_version" => @format_version,
      "base" => @base,
      "entries" => @entries,
      "files" => Enum.sort_by(vendored, & &1["path"])
    }

    File.write!(
      Path.join(root, "SOURCES.json"),
      [Jason.encode_to_iodata!(manifest, pretty: true), "\n"]
    )

    Mix.shell().info("Vendored the #{@format_version} schema into #{root}")
  end

  defp fetch!(path, root) do
    url = @base <> path
    target = Path.join(root, path)

    File.mkdir_p!(Path.dirname(target))
    download!(url, target)
    body = File.read!(target)
    decoded = Jason.decode!(body)

    closed!(decoded, path)
    Mix.shell().info("  #{path}")

    %{"path" => path, "url" => url, "sha256" => sha256(body)}
  end

  defp closed!(decoded, path) do
    embedded = embedded_ids(decoded, MapSet.new())

    remote =
      decoded
      |> references([])
      |> Enum.reject(&String.starts_with?(&1, "#"))
      |> Enum.map(fn reference ->
        [addressed | _fragment] = String.split(reference, "#", parts: 2)
        addressed
      end)
      |> Enum.uniq()

    case Enum.reject(remote, &MapSet.member?(embedded, &1)) do
      [] ->
        Mix.shell().info("  #{path} answers its own #{length(remote)} remote references")

      [unanswered | _rest] ->
        Mix.raise("#{path} references #{unanswered}, which nothing in it declares an $id for")
    end
  end

  defp embedded_ids(%{} = map, found) do
    found = if is_binary(map["$id"]), do: MapSet.put(found, map["$id"]), else: found
    Enum.reduce(map, found, fn {_key, value}, found -> embedded_ids(value, found) end)
  end

  defp embedded_ids(list, found) when is_list(list),
    do: Enum.reduce(list, found, &embedded_ids/2)

  defp embedded_ids(_scalar, found), do: found

  defp references(%{} = map, found) do
    Enum.reduce(map, found, fn
      {"$ref", value}, found when is_binary(value) -> [value | found]
      {_key, value}, found -> references(value, found)
    end)
  end

  defp references(list, found) when is_list(list), do: Enum.reduce(list, found, &references/2)
  defp references(_scalar, found), do: found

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
