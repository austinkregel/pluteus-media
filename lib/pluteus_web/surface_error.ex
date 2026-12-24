defmodule PluteusWeb.NotFoundError do
  @moduledoc "Raised where a path names no held work or surface."

  defexception [:message]

  defimpl Plug.Exception do
    def status(_exception), do: 404
    def actions(_exception), do: []
  end
end

defmodule PluteusWeb.BadRequestError do
  @moduledoc "Raised where a request is malformed."

  defexception [:message]

  defimpl Plug.Exception do
    def status(_exception), do: 400
    def actions(_exception), do: []
  end
end

defmodule PluteusWeb.GoneError do
  @moduledoc "Raised where a held res was recycled into the bin or purged."

  defexception [:message]

  defimpl Plug.Exception do
    def status(_exception), do: 410
    def actions(_exception), do: []
  end
end
