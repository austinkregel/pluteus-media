defmodule Pluteus.Oidc.Registration do
  @moduledoc "The client a provider registered for this deployment, its secrets encrypted."

  use Ecto.Schema

  import Ecto.Changeset

  @cipher :aes_256_gcm
  @nonce 12
  @tag 16

  @primary_key {:issuer, :string, autogenerate: false}
  schema "oidc_registrations" do
    field :client_id, :string
    field :client_secret_sealed, :binary, redact: true
    field :access_token_sealed, :binary, redact: true
    field :client_uri, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "A registration holding the credentials a provider issued, sealed under the key."
  @spec changeset(t(), map(), binary()) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = registration, issued, key) do
    registration
    |> cast(issued, [:issuer, :client_id, :client_uri])
    |> sealed(:client_secret_sealed, issued[:client_secret], key)
    |> sealed(:access_token_sealed, issued[:access_token], key)
    |> validate_required([
      :issuer,
      :client_id,
      :client_secret_sealed,
      :access_token_sealed,
      :client_uri
    ])
  end

  @spec client_secret!(t(), binary()) :: String.t()
  def client_secret!(%__MODULE__{} = registration, key),
    do: open!(registration, :client_secret_sealed, key)

  @spec access_token!(t(), binary()) :: String.t()
  def access_token!(%__MODULE__{} = registration, key),
    do: open!(registration, :access_token_sealed, key)

  defp sealed(changeset, _field, nil, _key), do: changeset

  defp sealed(changeset, field, secret, key) do
    nonce = :crypto.strong_rand_bytes(@nonce)
    holder = holder(get_field(changeset, :issuer), field)

    {text, tag} =
      :crypto.crypto_one_time_aead(@cipher, key, nonce, secret, holder, @tag, true)

    put_change(changeset, field, nonce <> tag <> text)
  end

  defp open!(registration, field, key) do
    <<nonce::binary-size(@nonce), tag::binary-size(@tag), text::binary>> =
      Map.fetch!(registration, field)

    holder = holder(registration.issuer, field)

    case :crypto.crypto_one_time_aead(@cipher, key, nonce, text, holder, tag, false) do
      secret when is_binary(secret) ->
        secret

      :error ->
        raise "the registration with #{registration.issuer} does not open: it was sealed " <>
                "under another OIDC_CLIENT_KEY"
    end
  end

  defp holder(issuer, field), do: "#{field}/#{issuer}"
end
