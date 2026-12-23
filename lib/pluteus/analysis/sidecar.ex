defmodule Pluteus.Analysis.Sidecar do
  @moduledoc "The analysing sidecar, reached over HTTP."

  @behaviour Pluteus.Analysis.Tool

  @impl true
  def describe do
    case request(:get, "/describe", nil) do
      {:ok, 200, %{"name" => name, "version" => version, "schema_version" => schema_version}} ->
        {:ok, %{name: name, version: version, schema_version: schema_version}}

      {:ok, status, body} ->
        {:error, :transient, {:unexpected, status, body}}

      {:error, reason} ->
        {:error, :transient, reason}
    end
  end

  @impl true
  def analyse(request) do
    case request(:post, "/analyse", request) do
      {:ok, 200, response} -> {:ok, response}
      {:ok, 422, body} -> {:error, :permanent, {422, body}}
      {:ok, status, body} -> {:error, :transient, {status, body}}
      {:error, reason} -> {:error, :transient, reason}
    end
  end

  defp request(method, path, body) do
    url = String.to_charlist(config(:url) <> path)
    options = [timeout: config(:timeout_ms), connect_timeout: 5_000]

    http_request =
      case method do
        :get -> {url, []}
        :post -> {url, [], ~c"application/json", Jason.encode!(body)}
      end

    case :httpc.request(method, http_request, options, body_format: :binary) do
      {:ok, {{_version, status, _reason}, headers, response}} ->
        {:ok, status, read_body(media_type(headers), response)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp media_type(headers) do
    case List.keyfind(headers, ~c"content-type", 0) do
      {_name, value} -> value |> to_string() |> String.split(";") |> hd() |> String.trim()
      nil -> nil
    end
  end

  defp read_body("application/json", response), do: Jason.decode!(response)
  defp read_body(_text, response), do: response

  defp config(key), do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
