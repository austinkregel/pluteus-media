defmodule Pluteus.Corpus.Repo do
  @moduledoc """
  The corpora's own database (spec-05 §5.5, §5.7).

  Holds published corpus data: each corpus in a schema of its own, and the record of which
  snapshot of each is held. `Pluteus.Backup` classifies all of it as excluded, since every
  corpus is refetched after loss. Match records drawn from a corpus live in the
  catalogue's database.

  It logs nothing.

  `:priv` is set in configuration.
  """
  use Ecto.Repo,
    otp_app: :pluteus,
    adapter: Ecto.Adapters.Postgres
end
