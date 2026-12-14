defmodule Pluteus.Principals.AppPassword do
  @moduledoc """
  The password a principal signs one app in with (spec-07 §3.2).

  The deployment generates it, so it is never the password a person uses anywhere else.
  It is twenty characters of a 32-letter alphabet, which is 100 bits, in groups of four
  that a person can read off one screen and type on another. The alphabet leaves out `i`,
  `l`, `o` and `u`.

  Two forms of it are stored. The digest finds the credential an app password presented
  whole belongs to. The sealed form is the password itself, encrypted: the Subsonic
  protocol's token is `md5(password + salt)`, and checking one needs the password.

  It is sealed with AES-256-GCM under the deployment's key, and the credential's device
  and principal are authenticated with it, so a sealed password moved onto another
  credential does not open. One that does not open raises.
  """

  alias Pluteus.Principals.DeviceCredential

  @alphabet List.to_tuple(~c"0123456789abcdefghjkmnpqrstvwxyz")
  @length 20

  @cipher :aes_256_gcm
  @nonce 12
  @tag 16

  @doc """
  A new app password.
  """
  @spec generate() :: String.t()
  def generate do
    @length
    |> :crypto.strong_rand_bytes()
    |> :binary.bin_to_list()
    |> Enum.map(&elem(@alphabet, rem(&1, tuple_size(@alphabet))))
    |> Enum.chunk_every(4)
    |> Enum.join("-")
  end

  @spec digest(String.t()) :: String.t()
  def digest(password), do: :sha256 |> :crypto.hash(password) |> Base.encode16(case: :lower)

  @doc """
  An app password encrypted for the credential that holds it.
  """
  @spec seal(String.t(), Ecto.UUID.t(), Ecto.UUID.t()) :: binary()
  def seal(password, device_id, principal_id) do
    nonce = :crypto.strong_rand_bytes(@nonce)

    {sealed, tag} =
      :crypto.crypto_one_time_aead(
        @cipher,
        key(),
        nonce,
        password,
        holder(device_id, principal_id),
        @tag,
        true
      )

    nonce <> tag <> sealed
  end

  @doc """
  The app password a credential holds.
  """
  @spec open!(DeviceCredential.t()) :: String.t()
  def open!(%DeviceCredential{password_sealed: sealed} = credential) do
    <<nonce::binary-size(@nonce), tag::binary-size(@tag), text::binary>> = sealed

    case :crypto.crypto_one_time_aead(
           @cipher,
           key(),
           nonce,
           text,
           holder(credential.device_id, credential.principal_id),
           tag,
           false
         ) do
      password when is_binary(password) ->
        password

      :error ->
        raise "the app password on device #{credential.device_id} does not open: it was " <>
                "sealed under another APP_PASSWORD_KEY, or for another credential"
    end
  end

  @doc """
  Whether a credential's app password is the one presented whole.
  """
  @spec presented?(DeviceCredential.t(), String.t()) :: boolean()
  def presented?(%DeviceCredential{} = credential, password),
    do: Plug.Crypto.secure_compare(credential.password_digest, digest(password))

  @doc """
  Whether a Subsonic token was made from a credential's app password and this salt.
  """
  @spec token?(DeviceCredential.t(), String.t(), String.t()) :: boolean()
  def token?(%DeviceCredential{} = credential, token, salt) do
    expected = :md5 |> :crypto.hash(open!(credential) <> salt) |> Base.encode16(case: :lower)

    Plug.Crypto.secure_compare(expected, String.downcase(token))
  end

  defp key, do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(:key)

  defp holder(device_id, principal_id), do: "#{device_id}/#{principal_id}"
end
