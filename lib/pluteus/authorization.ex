defmodule Pluteus.Authorization do
  @moduledoc "The powers a principal holds, and the operations a device credential may be granted."

  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Principals.Principal

  @administration ~w(
    set_role retire_principal add_identity_to_another revoke_anothers_device
    empty_anothers_deletion approve_storage_service revoke_storage_service
  )a

  @grants DeviceCredential.grantable()

  @denied ~w(add_identity_to_self write_catalog)a

  @doc "Whether a principal holds an administrative power."
  @spec may?(Principal.t(), atom()) :: boolean()
  def may?(%Principal{role: "administrator", retired_at: nil}, power)
      when power in @administration,
      do: true

  def may?(%Principal{}, power) when power in @administration, do: false

  @doc "Every administrative operation."
  @spec administration() :: [atom()]
  def administration, do: @administration

  @doc "Every operation a credential's grant may name."
  @spec grantable() :: [atom()]
  def grantable, do: @grants

  @doc "Whether a credential's recorded grant covers an operation."
  @spec granted?(DeviceCredential.t(), atom()) :: boolean()
  def granted?(%DeviceCredential{granted: granted}, operation) when operation in @grants,
    do: operation in granted

  def granted?(%DeviceCredential{}, operation)
      when operation in @administration or operation in @denied,
      do: false

  @doc "Every operation a principal's role may grant a credential."
  @spec grantable_to(Principal.t()) :: [atom()]
  def grantable_to(%Principal{role: role}) when role in ["administrator", "member"], do: @grants

  @doc "The grant a list of operation names makes for a principal."
  @spec grant(Principal.t(), [term()]) ::
          {:ok, [atom(), ...]} | {:error, :empty | {:unknown, term()}}
  def grant(%Principal{}, []), do: {:error, :empty}

  def grant(%Principal{} = principal, names) when is_list(names) do
    grantable = grantable_to(principal)
    known = Enum.map(grantable, &Atom.to_string/1)

    case Enum.reject(names, &(&1 in known)) do
      [] -> {:ok, Enum.filter(grantable, &(Atom.to_string(&1) in names))}
      [unknown | _rest] -> {:error, {:unknown, unknown}}
    end
  end
end
