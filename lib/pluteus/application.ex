defmodule Pluteus.Application do
  @moduledoc false

  use Application

  alias Pluteus.Jobs.Presence
  alias Pluteus.Storage.Mount

  @impl true
  def start(_type, _args) do
    :ok = Mount.ensure!()
    :ok = Pluteus.Operations.relay_job_events()

    run_name = Presence.run_name()

    children = [
      PluteusWeb.Telemetry,
      Pluteus.Repo,
      Pluteus.Jobs.Repo,
      Pluteus.Corpus.Repo,
      {DNSCluster, query: Application.get_env(:pluteus, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Pluteus.PubSub},
      {Task.Supervisor, name: PluteusWeb.Tasks},
      presence(run_name),
      {Oban, :pluteus |> Application.fetch_env!(Oban) |> Keyword.put(:node, run_name)},
      Pluteus.Changes.Consumption,
      release(),
      onboarding(),
      design_watcher(),
      PluteusWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Pluteus.Supervisor]
    Supervisor.start_link(children ++ sign_in(), opts)
  end

  defp sign_in do
    if Phoenix.Endpoint.server?(:pluteus, PluteusWeb.Endpoint),
      do: Pluteus.Oidc.children(&PluteusWeb.Endpoint.url/0),
      else: []
  end

  defp onboarding do
    if Application.fetch_env!(:pluteus, :announce_onboarding),
      do: Supervisor.child_spec({Task, &Pluteus.Onboarding.announce/0}, restart: :temporary),
      else: Supervisor.child_spec({Task, fn -> :ok end}, restart: :temporary)
  end

  defp presence(run_name) do
    if Keyword.fetch!(Application.fetch_env!(:pluteus, Presence), :start),
      do: {Presence, run_name},
      else: Supervisor.child_spec({Task, fn -> :ok end}, restart: :temporary, id: :no_presence)
  end

  defp design_watcher do
    if Keyword.fetch!(Application.fetch_env!(:pluteus, Pluteus.Design.Watcher), :start),
      do: Pluteus.Design.Watcher,
      else: Supervisor.child_spec({Task, fn -> :ok end}, restart: :temporary, id: :no_watcher)
  end

  defp release do
    if Keyword.fetch!(Application.fetch_env!(:pluteus, Pluteus.Changes.Release), :start),
      do: Pluteus.Changes.Release,
      else: Supervisor.child_spec({Task, fn -> :ok end}, restart: :temporary, id: :no_release)
  end

  @impl true
  def config_change(changed, _new, removed) do
    PluteusWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
