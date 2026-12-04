defmodule Pluteus.Library do
  @moduledoc """
  The library roots: directories the household keeps media in, which the deployment
  catalogues where they lie and never writes to ([spec-04] §4.7).

  A root is configuration — a name, the path it is mounted at, and the verification
  interval its assets take ([spec-03] §5.3) — and its name is what an asset records
  alongside its path, so a root's mount point can move without a single record
  changing.

  ## Mounted, or not read

  An unmounted share is an empty directory, and a pass that read one would find every
  holding in it gone. So a root is read only while its `.pluteus/mount-check` file is
  there, which the household places: the deployment writes nothing in a root, and a
  deployment that placed its own sentinel would be answering the question by asking
  itself.

  Primary storage and the inbox are checked before the application starts, since
  nothing works without them. A root is checked by the pass about to read it, because
  one share coming back late from a power cut is no reason for the whole catalogue to
  be unreachable.
  """

  alias Pluteus.Storage.Mount
  alias Pluteus.Storage.NotMountedError

  defmodule Root do
    @moduledoc """
    One library root, as configured.
    """
    @enforce_keys [:name, :path, :verification_interval_seconds]
    defstruct [:name, :path, :verification_interval_seconds]

    @type t :: %__MODULE__{
            name: String.t(),
            path: Path.t(),
            verification_interval_seconds: pos_integer()
          }
  end

  @doc """
  Every configured root. None is a deployment that keeps no library outside itself.

  Raises for a root configured wrongly — a name that is not a plain lowercase word, a
  relative path, an interval that is not a positive number of seconds, or a name or a
  path given twice — since a root misread is a library catalogued under the wrong name
  or not at all.
  """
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

  @doc """
  The root a name stands for. A name no root carries is a record naming a library the
  deployment no longer knows of, and raises rather than being read from nowhere.
  """
  @spec root!(String.t()) :: Root.t()
  def root!(name) do
    Enum.find(roots(), &(&1.name == name)) ||
      raise ArgumentError, "no library root is configured under the name #{inspect(name)}"
  end

  @doc """
  Raises unless the root carries its sentinel, naming the root and saying that nothing
  was read.
  """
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

  @doc """
  Whether the root carries its sentinel.
  """
  @spec mounted?(Root.t()) :: boolean()
  def mounted?(%Root{path: path}), do: File.regular?(Path.join(path, Mount.sentinel()))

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
