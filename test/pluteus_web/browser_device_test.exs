defmodule PluteusWeb.BrowserDeviceTest do
  @moduledoc "The device a browser reaching the interface is."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Principals.Device, as: DeviceRow
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Repo
  alias PluteusWeb.Device

  setup %{conn: conn} do
    %{conn: conn |> through_proxy(a_subject()) |> on_a_surface()}
  end

  describe "spec-06 §4.1. A browser profile is a device the principal holds a credential on" do
    test "a browser carrying no device is enrolled, and told which it is", %{conn: conn} do
      answered = get(conn, ~p"/everything")

      assert [device] = Repo.all(DeviceRow)
      assert answered.resp_cookies[Device.cookie()].value == device.id
    end

    test "the credential holds no app password, so none can reach it", %{conn: conn} do
      get(conn, ~p"/everything")

      assert [%DeviceCredential{password_digest: nil, password_sealed: nil, revoked_at: nil}] =
               Repo.all(DeviceCredential)
    end

    test "the same browser returning is the same device", %{conn: conn} do
      first = get(conn, ~p"/everything")

      conn
      |> Plug.Test.put_req_cookie(Device.cookie(), first.resp_cookies[Device.cookie()].value)
      |> get(~p"/everything")

      assert [_one] = Repo.all(DeviceRow)
    end

    test "two principals sharing a browser profile are one screen with two credentials",
         %{conn: conn} do
      first = get(conn, ~p"/everything")
      remembered = first.resp_cookies[Device.cookie()].value

      Phoenix.ConnTest.build_conn()
      |> through_proxy(a_subject("bob"))
      |> on_a_surface()
      |> Plug.Test.put_req_cookie(Device.cookie(), remembered)
      |> get(~p"/everything")

      assert [_one] = Repo.all(DeviceRow)
      assert [_ada, _bob] = Repo.all(DeviceCredential)
    end

    test "a cookie naming nothing this deployment holds enrols rather than raising",
         %{conn: conn} do
      answered =
        conn
        |> Plug.Test.put_req_cookie(Device.cookie(), "not an identifier")
        |> get(~p"/everything")

      assert answered.status == 200
      assert [device] = Repo.all(DeviceRow)
      assert answered.resp_cookies[Device.cookie()].value == device.id
    end
  end

  describe "spec-06 §4.1. A revoked credential stays revoked" do
    test "the browser is left with no device, and why is carried", %{conn: conn} do
      first = get(conn, ~p"/everything")
      remembered = first.resp_cookies[Device.cookie()].value

      [credential] = Repo.all(DeviceCredential)

      {:ok, _} =
        credential
        |> Ecto.Changeset.change(
          revoked_at: DateTime.utc_now(),
          revoked_by: credential.principal_id
        )
        |> Repo.update()

      again =
        conn
        |> Plug.Test.put_req_cookie(Device.cookie(), remembered)
        |> get(~p"/everything")

      assert again.assigns.device_id == nil
      assert again.assigns.device_revoked =~ "at "
      assert [_only_the_revoked_one] = Repo.all(DeviceCredential)
    end
  end

  describe "spec-07 §3.2. The label names the client and where it reached from" do
    test "a client sending hints is named by what it says about itself", %{conn: conn} do
      conn
      |> Plug.Conn.put_req_header("sec-ch-ua", ~s|"Not=A?Brand";v="24", "Chromium";v="140"|)
      |> Plug.Conn.put_req_header("sec-ch-ua-platform", ~s|"Linux"|)
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.42")
      |> get(~p"/everything")

      assert [%DeviceRow{label: "Chromium on Linux at 192.168.1.42"}] = Repo.all(DeviceRow)
    end

    test "a hint's placeholder brands are passed over for the brand that is listed",
         %{conn: conn} do
      conn
      |> Plug.Conn.put_req_header(
        "sec-ch-ua",
        ~s|"Not_A Brand";v="8", "Chromium";v="120", "Microsoft Edge";v="120"|
      )
      |> Plug.Conn.put_req_header("sec-ch-ua-platform", ~s|"Windows"|)
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.46")
      |> get(~p"/everything")

      assert [%DeviceRow{label: "Edge on Windows at 192.168.1.46"}] = Repo.all(DeviceRow)
    end

    test "a client sending none is named by the convention its agent follows", %{conn: conn} do
      agent = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"

      conn
      |> Plug.Conn.put_req_header("user-agent", agent)
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.43")
      |> get(~p"/everything")

      assert [%DeviceRow{label: "Firefox on Linux at 192.168.1.43"}] = Repo.all(DeviceRow)
    end

    test "a Chromium browser is named by its own token and not the Safari it carries",
         %{conn: conn} do
      for {agent, address, named} <- [
            {"Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) " <>
               "Chrome/140.0.0.0 Safari/537.36", "192.168.1.50", "Chrome on Linux"},
            {"Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) " <>
               "Chrome/140.0.0.0 Mobile Safari/537.36", "192.168.1.51", "Chrome on Android"},
            {"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " <>
               "(KHTML, like Gecko) Version/18.0 Safari/605.1.15", "192.168.1.52",
             "Safari on macOS"},
            {"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " <>
               "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36 Edg/120.0.0.0", "192.168.1.53",
             "Edge on Windows"},
            {"Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) " <>
               "Chrome/120.0.0.0 Mobile Safari/537.36 EdgA/120.0.0.0", "192.168.1.54",
             "Edge on Android"}
          ] do
        conn
        |> Plug.Conn.put_req_header("user-agent", agent)
        |> Plug.Conn.put_req_header("x-real-ip", address)
        |> get(~p"/everything")

        assert Repo.get_by!(DeviceRow, label: "#{named} at #{address}")
      end
    end

    test "a client stating nothing usable is an unknown browser", %{conn: conn} do
      conn
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.44")
      |> get(~p"/everything")

      assert [%DeviceRow{label: label}] = Repo.all(DeviceRow)
      assert label == "Unknown browser at 192.168.1.44"
    end

    test "an agent naming no listed browser is an unknown browser", %{conn: conn} do
      conn
      |> Plug.Conn.put_req_header("user-agent", "curl/8.5.0")
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.47")
      |> get(~p"/everything")

      assert [%DeviceRow{label: "Unknown browser at 192.168.1.47"}] = Repo.all(DeviceRow)
    end

    test "a returning browser's device is relabelled by what it says now", %{conn: conn} do
      first =
        conn
        |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.48")
        |> get(~p"/everything")

      [device] = Repo.all(DeviceRow)

      {:ok, _} =
        device |> Ecto.Changeset.change(label: "Firefox/140.0 at 192.168.1.48") |> Repo.update()

      conn
      |> Plug.Test.put_req_cookie(Device.cookie(), first.resp_cookies[Device.cookie()].value)
      |> Plug.Conn.put_req_header(
        "user-agent",
        "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
      )
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.49")
      |> get(~p"/everything")

      assert [%DeviceRow{label: "Firefox on Linux at 192.168.1.49"}] = Repo.all(DeviceRow)
    end

    test "a device holding an app password keeps the label it was given", %{conn: conn} do
      principal_id = get(conn, ~p"/everything").assigns.principal.id

      {:ok, %{device: device}} =
        Pluteus.Principals.create_app_password(principal_id, "Feishin on the desk", [:stream])

      conn
      |> Plug.Test.put_req_cookie(Device.cookie(), device.id)
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.55")
      |> get(~p"/everything")

      assert Repo.get!(DeviceRow, device.id).label == "Feishin on the desk"
    end

    test "the address is the one the proxy observed, not the one the browser claimed",
         %{conn: conn} do
      conn
      |> Plug.Conn.put_req_header("x-forwarded-for", "10.0.0.1, 192.168.1.45")
      |> Plug.Conn.put_req_header("x-real-ip", "192.168.1.45")
      |> get(~p"/everything")

      assert [%DeviceRow{label: label}] = Repo.all(DeviceRow)
      assert label =~ "192.168.1.45"
      refute label =~ "10.0.0.1"
    end
  end

  describe "spec-01 §11.4 A device is enrolled only where a surface renders" do
    test "a device that has declared no surface is sent away before it is enrolled" do
      asked = get(through_proxy(Phoenix.ConnTest.build_conn(), a_subject()), ~p"/everything")

      assert redirected_to(asked) =~ "/surface"
      assert Repo.all(DeviceRow) == []
    end

    test "a request carrying no principal enrols nothing" do
      refused = get(on_a_surface(Phoenix.ConnTest.build_conn()), ~p"/everything")

      assert refused.status in 401..403
      assert Repo.all(DeviceRow) == []
    end
  end
end
