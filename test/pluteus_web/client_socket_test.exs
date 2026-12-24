defmodule PluteusWeb.ClientSocketTest do
  @moduledoc "Socket connection and topic join rules."

  use Pluteus.DataCase, async: true

  import Phoenix.ChannelTest
  import PluteusWeb.ConnCase, only: [issuer: 0]

  alias Pluteus.Administration
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias PluteusWeb.ClientSocket
  alias PluteusWeb.PrincipalChannel

  @endpoint PluteusWeb.Endpoint
  @subject "ada@example.test"

  describe "1. The socket refuses what carries no signed-in session" do
    test "no session, an empty one, or one that has run out is refused" do
      Principals.admit(issuer(), @subject)

      for session <- [nil, %{}, held(@subject, 0), held("nobody", now())] do
        assert {:error, "unauthenticated"} =
                 connect(ClientSocket, %{}, connect_info: %{session: session})
      end
    end

    test "an app password is not a credential for it", %{actor: actor} do
      %{password: password} = PrincipalFixtures.an_app_password(actor.id, "Phone")

      assert {:error, "unauthenticated"} =
               connect(ClientSocket, %{"apiKey" => password}, connect_info: %{session: nil})
    end

    test "a retired principal is refused" do
      assert {:ok, _socket} = connect_as(@subject)

      principal = Principals.principal_for(issuer(), @subject)
      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      {:ok, _} = Administration.retire_principal(admin, principal.id)

      assert {:error, "retired"} = connect_as(@subject)
    end

    test "it is disconnected with the session it was opened under" do
      {:ok, socket} = connect_as(@subject)

      assert socket.id == "sessions:one"
    end
  end

  describe "13. No principal can join another's topic" do
    test "its own topic is joinable, and another's is not" do
      {:ok, socket} = connect_as(@subject)
      principal = Principals.principal_for(issuer(), @subject)
      {:ok, other} = Principals.create_principal(%{role: "member"})

      assert {:ok, _reply, _channel} =
               subscribe_and_join(socket, PrincipalChannel, "principal:#{principal.id}")

      assert {:error, %{reason: "not_permitted"}} =
               subscribe_and_join(socket, PrincipalChannel, "principal:#{other.id}")
    end
  end

  defp connect_as(subject) do
    Principals.admit(issuer(), subject)

    connect(ClientSocket, %{}, connect_info: %{session: held(subject, now())})
  end

  defp held(subject, at) do
    %{
      "signed_in" => %{"issuer" => issuer(), "subject" => subject, "id_token" => "", "at" => at},
      "live_socket_id" => "sessions:one"
    }
  end

  defp now, do: System.os_time(:second)
end
