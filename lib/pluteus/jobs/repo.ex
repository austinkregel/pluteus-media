defmodule Pluteus.Jobs.Repo do
  @moduledoc "The job queue's own database."

  use Ecto.Repo,
    otp_app: :pluteus,
    adapter: Ecto.Adapters.Postgres
end
