defmodule Pluteus.OidcTest do
  @moduledoc "Registration with a provider, and what is believed of a returning browser."

  use Pluteus.DataCase, async: true

  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registrar
  alias Pluteus.Oidc.Registration
  alias Pluteus.OidcProviderFake
  alias Pluteus.Repo

  @here "https://pluteus.test"
  @moved "https://media.test"

  setup do
    provider = OidcProviderFake.start!()

    config = %{
      issuer: provider.issuer,
      client: {:registered, OidcProviderFake.initial_access_token()},
      key: :crypto.strong_rand_bytes(32)
    }

    %{provider: provider, config: config}
  end

  describe "RFC 7591 registration" do
    test "the first start registers this deployment's addresses", context do
      :ok = Registrar.establish!(context.config, @here)

      assert [{"POST", sent}] = OidcProviderFake.requests(context.provider)
      assert sent["redirect_uris"] == [@here <> "/auth/callback"]
      assert sent["post_logout_redirect_uris"] == [@here <> "/auth/signed-out"]
      assert sent["scope"] == "openid profile email"

      {id, secret} = Oidc.client!(context.config)
      assert secret == "secret-#{id}"
    end

    test "neither secret is stored as it was issued", %{config: config} do
      :ok = Registrar.establish!(config, @here)
      held = Repo.get!(Registration, config.issuer)

      refute held.client_secret_sealed =~ "secret-"
      refute held.access_token_sealed =~ "registration-token-"

      assert_raise RuntimeError, ~r/another OIDC_CLIENT_KEY/, fn ->
        Registration.client_secret!(held, :crypto.strong_rand_bytes(32))
      end
    end

    test "a refused initial access token raises and stores nothing", %{config: config} do
      assert_raise RuntimeError, ~r/401, invalid_token/, fn ->
        Registrar.establish!(%{config | client: {:registered, "expired"}}, @here)
      end

      assert Repo.get(Registration, config.issuer) == nil
    end

    test "with no client, token or registration, starting raises", %{config: config} do
      assert_raise RuntimeError, ~r/no client is configured/, fn ->
        Registrar.establish!(%{config | client: {:registered, nil}}, @here)
      end
    end

    test "a given client is used without asking the provider", context do
      config = %{context.config | client: {:given, "7", "given"}}
      :ok = Registrar.establish!(config, @here)

      assert OidcProviderFake.requests(context.provider) == []
      assert Oidc.client!(config) == {"7", "given"}
    end
  end

  describe "RFC 7592 management" do
    setup %{config: config} do
      :ok = Registrar.establish!(config, @here)
      %{config: %{config | client: {:registered, nil}}}
    end

    test "a later start without a token reads the registration and changes nothing", context do
      :ok = Registrar.establish!(context.config, @here)

      assert ["POST", "GET"] = methods(context.provider)
    end

    test "a changed address is updated under the same client", context do
      before = Oidc.client!(context.config)
      :ok = Registrar.establish!(context.config, @moved)

      assert ["POST", "GET", "PUT"] = methods(context.provider)
      {"PUT", sent} = List.last(OidcProviderFake.requests(context.provider))
      assert sent["redirect_uris"] == [@moved <> "/auth/callback"]
      assert Oidc.client!(context.config) == before
    end

    test "a revoked registration raises, naming how to make another", context do
      OidcProviderFake.change(context.provider, :clients, %{})

      assert_raise RuntimeError, ~r/mix pluteus.oidc.register/, fn ->
        Registrar.establish!(context.config, @here)
      end
    end

    test "deregistering deletes it at the provider and here", context do
      held = Repo.get!(Registration, context.config.issuer)
      :ok = Registrar.deregister!(held, context.config)

      assert OidcProviderFake.held(context.provider, :clients) == %{}
      assert Repo.get(Registration, context.config.issuer) == nil
    end
  end

  describe "spec-06 §3.2. A returning browser" do
    setup %{config: config} do
      :ok = Registrar.establish!(config, @here)
      worker = :"provider_#{System.unique_integer([:positive])}"
      start_supervised!(Oidc.worker(config, worker))

      %{worker: worker}
    end

    test "is who the provider says", context do
      assert {:ok, arrival} = signed_in(context)
      assert arrival.issuer == context.config.issuer
      assert arrival.subject == "1"
      assert arrival.email == "ada@household.test"
    end

    test "is refused with another attempt's verifier", context do
      assert {:error, _reason} = signed_in(context, &%{&1 | verifier: String.duplicate("a", 43)})
    end

    test "is refused with another attempt's nonce", context do
      assert {:error, _reason} = signed_in(context, &%{&1 | nonce: "another"})
    end

    test "is refused where the token is for another client, issuer or time", context do
      for claims <- [
            %{"aud" => "another"},
            %{"iss" => "https://another.test"},
            %{"exp" => System.os_time(:second) - 60}
          ] do
        OidcProviderFake.change(context.provider, :claims, claims)
        assert {:error, _reason} = signed_in(context)
      end
    end

    test "is refused where another key signed the token", context do
      OidcProviderFake.change(
        context.provider,
        :signing_key,
        JOSE.JWK.generate_key({:rsa, 2048})
      )

      assert {:error, _reason} = signed_in(context)
    end

    test "is refused where no ID token came", context do
      OidcProviderFake.change(context.provider, :without_id_token, true)
      assert signed_in(context) == {:error, :no_id_token}
    end

    test "cannot bring one code twice", %{config: config, worker: worker} = context do
      {code, attempt} = authorized(context)

      assert {:ok, _arrival} = Oidc.arrive(config, worker, @here, code, attempt)
      assert {:error, _reason} = Oidc.arrive(config, worker, @here, code, attempt)
    end
  end

  defp signed_in(%{config: config, worker: worker} = context, altered \\ & &1) do
    {code, attempt} = authorized(context)
    Oidc.arrive(config, worker, @here, code, altered.(attempt))
  end

  defp authorized(%{config: config, worker: worker}) do
    {:ok, url, attempt} = Oidc.depart(config, worker, @here)

    {:ok, {{_version, 302, _reason}, headers, _body}} =
      :httpc.request(:get, {String.to_charlist(url), []}, [autoredirect: false], [])

    back = headers |> List.keyfind(~c"location", 0) |> elem(1) |> to_string() |> URI.parse()
    returned = URI.decode_query(back.query)
    assert returned["state"] == attempt.state

    {returned["code"], attempt}
  end

  defp methods(provider), do: Enum.map(OidcProviderFake.requests(provider), &elem(&1, 0))
end
