ExUnit.start(max_cases: 32)

File.rm_rf!(Pluteus.Storage.root())
Pluteus.Storage.Mount.mark!()

for root <- Pluteus.Library.roots() do
  sentinel = Path.join(root.path, Pluteus.Storage.Mount.sentinel())
  File.mkdir_p!(Path.dirname(sentinel))
  File.write!(sentinel, "")
end

case Pluteus.Repo.get_by(Pluteus.Principals.Principal, role: "system") do
  nil -> {:ok, _} = Pluteus.Principals.create_principal(%{role: "system"})
  _system -> :ok
end

case Pluteus.Annotations.record_tool_version("ffprobe", Pluteus.Ingest.Streams.ffprobe_version()) do
  {:ok, _version} -> :ok
  {:error, reason} -> raise "the probe's tool version could not be recorded: #{inspect(reason)}"
end

Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Repo, :manual)
Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Jobs.Repo, :manual)
Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Corpus.Repo, :manual)

File.rm_rf!(Pluteus.Corpus.directory())

{:ok, _listener} =
  Bandit.start_link(
    plug: PluteusWeb.Endpoint,
    scheme: :http,
    ip: {127, 0, 0, 1},
    port: Application.fetch_env!(:pluteus, PluteusWeb.Endpoint)[:http][:port]
  )
