defmodule PluteusWeb.RawFormBody do
  @moduledoc "Keeps a form body as it arrived, alongside the parsed parameters."

  @spec read_body(Plug.Conn.t(), keyword()) ::
          {:ok, binary(), Plug.Conn.t()} | {:more, binary(), Plug.Conn.t()} | {:error, term()}
  def read_body(conn, opts) do
    with {:ok, body, conn} <- Plug.Conn.read_body(conn, opts) do
      {:ok, body, Plug.Conn.put_private(conn, :raw_form_body, body)}
    end
  end
end
