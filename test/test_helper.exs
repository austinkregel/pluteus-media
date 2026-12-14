ExUnit.start(max_cases: 32)

# The sandbox rolls back a test's rows and not the files it wrote, and
# `Ingest.find_stray_bytes/1` reads every file under the root.
File.rm_rf!(Pluteus.Storage.root())
Pluteus.Storage.Mount.mark!()

for root <- Pluteus.Library.roots() do
  sentinel = Path.join(root.path, Pluteus.Storage.Mount.sentinel())
  File.mkdir_p!(Path.dirname(sentinel))
  File.write!(sentinel, "")
end

# A deployment has exactly one System principal. It is made once, committed, before any
# test runs.
case Pluteus.Repo.get_by(Pluteus.Principals.Principal, role: "system") do
  nil -> {:ok, _} = Pluteus.Principals.create_principal(%{role: "system"})
  _system -> :ok
end

# Placement takes the probe's tool-version row. Under the sandbox no test's transaction
# commits, so the row is held until the test that inserted it ends, and other placing tests
# wait on it (spec-04 §6.4). It is made once, committed, before any test runs.
case Pluteus.Annotations.record_tool_version("ffprobe", Pluteus.Ingest.Streams.ffprobe_version()) do
  {:ok, _version} -> :ok
  {:error, reason} -> raise "the probe's tool version could not be recorded: #{inspect(reason)}"
end

Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Repo, :manual)
Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Jobs.Repo, :manual)
Ecto.Adapters.SQL.Sandbox.mode(Pluteus.Corpus.Repo, :manual)

# Fetched corpus files outlive the transaction that recorded them, as stored bytes do, so
# their scratch directory starts each run empty too.
File.rm_rf!(Pluteus.Corpus.directory())

# The one listener a browser-driven test reaches the interface through. It serves the
# endpoint's own pipeline behind the headers the authenticating proxy would have set.
#
# Started for every run. The port is the endpoint's configured one; a partitioned run
# would need it varied, as the database names already are.
{:ok, _listener} =
  Bandit.start_link(
    plug: Pluteus.Proxy,
    scheme: :http,
    ip: {127, 0, 0, 1},
    port: Pluteus.Proxy.port()
  )
