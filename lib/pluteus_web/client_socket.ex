defmodule PluteusWeb.ClientSocket do
  @moduledoc "The client socket, authenticated by forward authentication on connect."

  use Phoenix.Socket

  alias PluteusWeb.ForwardAuth

  channel "catalog", PluteusWeb.CatalogChannel
  channel "principal:*", PluteusWeb.PrincipalChannel

  @impl Phoenix.Socket
  def connect(_params, socket, connect_info) do
    config = Application.fetch_env!(:pluteus, ForwardAuth)

    for key <- [:secret_header, :subject_header],
        not String.starts_with?(Keyword.fetch!(config, key), "x-") do
      raise ArgumentError,
            "#{inspect(ForwardAuth)} #{key} must begin with \"x-\" to reach a socket"
    end

    case ForwardAuth.principal(connect_info.x_headers) do
      {:ok, principal} -> {:ok, assign(socket, :principal_id, principal.id)}
      {:error, type, _detail} -> {:error, type}
    end
  end

  @impl Phoenix.Socket
  def id(_socket), do: nil
end
