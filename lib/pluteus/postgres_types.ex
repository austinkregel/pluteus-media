Postgrex.Types.define(
  Pluteus.PostgresTypes,
  Pgvector.extensions() ++ Ecto.Adapters.Postgres.extensions(),
  json: Jason
)
