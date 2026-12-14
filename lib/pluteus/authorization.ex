defmodule Pluteus.Authorization do
  @moduledoc """
  What a principal may do beyond being a member (spec-06 §6.1), and what a
  credential on a device may do within that (§4.2).

  Who may use the deployment at all is the identity provider's decision, made before a
  request arrives. Every member may read and write the catalog. Nobody owns a work, and an
  Administrator has no more authority over the catalog than a Member does. The
  Administrator's additional powers act on principals and devices.

  `may?/2` asks what a *principal* may do and takes one. `granted?/2` asks what a
  *credential* may do and takes no principal, so a role cannot reach its answer (§4.2).
  """

  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Principals.Principal

  @administration ~w(
    set_role retire_principal add_identity_to_another revoke_anothers_device
    empty_anothers_deletion
  )a

  # Read from the column it constrains. The database's `grant_is_grantable` check constrains
  # the same column.
  @grants DeviceCredential.grantable()

  # §4.2: a narrowed credential MUST NOT grant any operation in §6.1's Administrator row,
  # or identity mapping (§3.3), whatever its principal's role. spec-10 §18.3 adds the
  # catalog writes of §15. Neither set is in `@grants`, and the clauses below refuse both.
  @denied ~w(add_identity_to_self write_catalog)a

  @doc """
  Whether a principal holds an administrative power. Only a serving
  Administrator does.
  """
  @spec may?(Principal.t(), atom()) :: boolean()
  def may?(%Principal{role: "administrator", retired_at: nil}, power)
      when power in @administration,
      do: true

  def may?(%Principal{}, power) when power in @administration, do: false

  @doc """
  Every operation in §6.1's Administrator row.
  """
  @spec administration() :: [atom()]
  def administration, do: @administration

  @doc """
  Every operation a credential's grant may name.
  """
  @spec grantable() :: [atom()]
  def grantable, do: @grants

  @doc """
  Whether a credential's recorded grant covers an operation.

  Takes no principal: a role cannot reach this answer, so a grant cannot widen when a
  role changes (§4.2).

  The administrative and identity-mapping operations answer `false`. An operation outside
  both sets raises, since nobody has classified it.
  """
  @spec granted?(DeviceCredential.t(), atom()) :: boolean()
  def granted?(%DeviceCredential{granted: granted}, operation) when operation in @grants,
    do: operation in granted

  def granted?(%DeviceCredential{}, operation)
      when operation in @administration or operation in @denied,
      do: false

  @doc """
  Every operation a principal's role may grant a credential on its device.

  There is no clause for the System principal: spec-06 §6.1 puts it outside §3's
  authentication path, so it has no device to enrol and asking raises.
  """
  @spec grantable_to(Principal.t()) :: [atom()]
  def grantable_to(%Principal{role: role}) when role in ["administrator", "member"], do: @grants
end
