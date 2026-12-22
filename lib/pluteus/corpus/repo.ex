defmodule Pluteus.Corpus.Repo do
  @moduledoc "The corpora's own database."

  use Ecto.Repo,
    otp_app: :pluteus,
    adapter: Ecto.Adapters.Postgres
end
