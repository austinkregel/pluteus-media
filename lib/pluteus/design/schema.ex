defmodule Pluteus.Design.Schema do
  @moduledoc "The vendored JSON Schema for the Design Tokens Format Module."

  @format_version "2025.10"

  @doc "The format version pinned."
  @spec format_version() :: String.t()
  def format_version, do: @format_version

  @doc "Where a version's vendored tree lives."
  @spec root(String.t()) :: Path.t()
  def root(version \\ @format_version) do
    :pluteus |> :code.priv_dir() |> Path.join("design/schemas/dtcg/#{version}")
  end

  @doc "What mix design.vendor recorded: the base URL, entries and every file's digest."
  @spec sources() :: map()
  def sources do
    root() |> Path.join("SOURCES.json") |> File.read!() |> Jason.decode!()
  end

  @doc "One of the pinned schemas, resolved and ready to validate with."
  @spec resolved(String.t()) :: ExJsonSchema.Schema.Root.t()
  def resolved(entry \\ "format") do
    sources()
    |> Map.fetch!("entries")
    |> Map.fetch!(entry)
    |> read!()
    |> ExJsonSchema.Schema.resolve()
  end

  @doc "One vendored file, decoded."
  @spec read!(String.t()) :: map()
  def read!(path) do
    root() |> Path.join(path) |> File.read!() |> Jason.decode!()
  end
end
