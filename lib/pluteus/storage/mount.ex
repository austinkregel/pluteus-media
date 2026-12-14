defmodule Pluteus.Storage.NotMountedError do
  @moduledoc """
  Raised when a root this deployment writes under is not the volume it should be.
  """
  defexception [:message]
end

defmodule Pluteus.Storage.Mount do
  @moduledoc """
  Checks that the volumes holding the household's bytes are mounted, through a sentinel
  file under each root.

  The sentinel is a regular file. Its content is not read. The inbox's sentinel is in
  `.pluteus`, which the ingest registry ignores.
  """

  alias Pluteus.Storage
  alias Pluteus.Storage.NotMountedError

  @sentinel ".pluteus/mount-check"

  @doc """
  The path, relative to a root, that stands for that root being mounted.
  """
  @spec sentinel() :: String.t()
  def sentinel, do: @sentinel

  @doc """
  Each root that must be mounted, with the name used in errors.
  """
  @spec roots() :: [{String.t(), Path.t()}]
  def roots do
    [
      {"primary storage", Storage.root()},
      {"the inbox", inbox()}
    ]
  end

  @doc """
  Raises unless every root carries its sentinel.
  """
  @spec ensure!() :: :ok
  def ensure! do
    Enum.each(roots(), fn {name, root} -> ensure!(name, root) end)
  end

  defp ensure!(name, root) do
    path = Path.join(root, @sentinel)

    if File.regular?(path) do
      :ok
    else
      raise NotMountedError, """
      #{name} is not mounted.

      #{root} does not carry #{@sentinel}, so it is either the wrong directory or a \
      mount point whose volume is absent. Nothing has been read or written.

      Where the volume is simply late, this will pass once it is mounted. Where the \
      directory is right and the file was never placed, create it.\
      """
    end
  end

  @doc """
  Places the sentinel under every root. A mounted volume's sentinel is placed by hand.
  """
  @spec mark!() :: :ok
  def mark! do
    Enum.each(roots(), fn {_name, root} ->
      path = Path.join(root, @sentinel)

      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "This file is how Pluteus knows the volume under it is mounted.\n")
    end)
  end

  defp inbox do
    :pluteus
    |> Application.fetch_env!(Pluteus.Ingest)
    |> Keyword.fetch!(:inbox)
  end
end
