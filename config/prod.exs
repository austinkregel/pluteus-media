import Config

config :pluteus, PluteusWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

config :pluteus, PluteusWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [
      hosts: ["localhost", "127.0.0.1"]
    ]
  ]

config :pluteus, secure_cookies: true

config :logger, level: :info
