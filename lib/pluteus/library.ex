defmodule Pluteus.Library do
  @moduledoc "The library roots: directories the household keeps media in, never written to."

  alias Pluteus.Storage.Direct
  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError

  defmodule Root do
    @moduledoc "One library root, as configured."
    @enforce_keys [:name, :path, :verification_interval_seconds]
    defstruct [:name, :path, :verification_interval_seconds, :surroundings]

    @type t :: %__MODULE__{
            name: String.t(),
            path: Path.t(),
            verification_interval_seconds: pos_integer(),
            surroundings: :ets.table() | nil
          }
  end

  @doc "Every configured root."
  @spec roots() :: [Root.t()]
  def roots do
    configured =
      :pluteus
      |> Application.fetch_env!(__MODULE__)
      |> Keyword.fetch!(:roots)
      |> Enum.map(&root/1)

    for {field, label} <- [name: "name", path: "path"],
        {value, [_one, _more | _rest]} <- Enum.group_by(configured, &Map.fetch!(&1, field)) do
      raise ArgumentError, "the library root #{label} #{inspect(value)} is configured twice"
    end

    configured
  end

  @doc "The root a name stands for."
  @spec root!(String.t()) :: Root.t()
  def root!(name) do
    Enum.find(roots(), &(&1.name == name)) ||
      raise ArgumentError, "no library root is configured under the name #{inspect(name)}"
  end

  @doc "Raises unless the root carries its sentinel."
  @spec ensure_mounted!(Root.t()) :: :ok
  def ensure_mounted!(%Root{} = root) do
    if mounted?(root) do
      :ok
    else
      raise NotMountedError, """
      The library root #{root.name} is not mounted.

      #{root.path} does not carry #{Mount.sentinel()}, so it is either the wrong \
      directory or a share whose volume is absent. Nothing in it has been read.

      Where the share is simply late, the next pass will read it once it is mounted. \
      Where the directory is right and the file was never placed, create it there: \
      Pluteus writes nothing in a library root, its own sentinel included.\
      """
    end
  end

  @doc "Whether the root carries its sentinel."
  @spec mounted?(Root.t()) :: boolean()
  def mounted?(%Root{path: path}), do: Direct.regular?(Path.join(path, Mount.sentinel()))

  defp root(%{name: name, path: path, verification_interval_seconds: interval} = given) do
    unless is_binary(name) and name =~ ~r/\A[a-z0-9][a-z0-9_-]*\z/,
      do: raise(ArgumentError, "#{inspect(name)} is not a library root name: #{inspect(given)}")

    unless is_binary(path) and Path.type(path) == :absolute,
      do:
        raise(
          ArgumentError,
          "the library root #{name} is not at an absolute path: #{inspect(path)}"
        )

    unless is_integer(interval) and interval > 0,
      do:
        raise(
          ArgumentError,
          "the library root #{name}'s verification interval is not a positive number of " <>
            "seconds: #{inspect(interval)}"
        )

    %Root{name: name, path: Path.expand(path), verification_interval_seconds: interval}
  end

  defp root(given),
    do:
      raise(
        ArgumentError,
        "a library root names its name, path and verification_interval_seconds: " <>
          inspect(given)
      )
end
