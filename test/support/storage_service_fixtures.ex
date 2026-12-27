defmodule Pluteus.StorageServiceFixtures do
  @moduledoc "Storage services as Pluteus meets them, and what one reports of the files it is given."

  alias Pluteus.Administration
  alias Pluteus.Library
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Service

  @doc "A key no service has presented."
  @spec a_key() :: String.t()
  def a_key, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc "What a service serving the roots named says of itself."
  @spec said([String.t()]) :: map()
  def said(roots), do: %{name: "nas", version: "1.0.0", roots: roots}

  @doc "A service serving the roots named that waits for approval."
  @spec a_waiting_service!([String.t()], String.t()) :: Service.t()
  def a_waiting_service!(roots, key \\ a_key()) do
    {:ok, service} = StorageServices.join(key, said(roots))
    service
  end

  @doc "A service serving the roots named that an Administrator approved."
  @spec an_approved_service!([String.t()], String.t()) :: Service.t()
  def an_approved_service!(roots, key \\ a_key()) do
    waiting = a_waiting_service!(roots, key)
    {:ok, service} = Administration.approve_storage_service(an_administrator!(), waiting.id)
    service
  end

  @doc "An Administrator."
  @spec an_administrator!() :: Principals.Principal.t()
  def an_administrator! do
    username = "admin#{System.unique_integer([:positive])}"
    {:ok, admin} = Principals.create_principal(%{role: "administrator", username: username})
    admin
  end

  @doc "The path of a piece of work beneath its configured root."
  @spec path_of(StorageServices.work()) :: Path.t()
  def path_of(work), do: Path.join(Library.root!(work.root).path, work.path)

  @doc "What a service that reads the file of a piece of work reports of it."
  @spec read(StorageServices.work()) :: StorageServices.report()
  def read(work) do
    path = path_of(work)
    %File.Stat{size: size, mtime: mtime} = File.stat!(path, time: :posix)
    {:ok, sample} = Storage.sample_file(path, size)
    digest = :sha256 |> :crypto.hash(File.read!(path)) |> Base.encode16(case: :lower)
    {:read, %{size: size, mtime: mtime, sample: sample, digest: digest}}
  end

  @doc "Gives a service one batch of files and records its reading of each."
  @spec read_all!(Service.t()) :: [Ecto.UUID.t()]
  def read_all!(service) do
    {:ok, given} = StorageServices.claim(service, service.roots)

    for work <- given do
      :recorded = StorageServices.report(service, work.lease, read(work))
      work.asset_id
    end
  end
end
