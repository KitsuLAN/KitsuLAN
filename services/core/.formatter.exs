[
  # DSL описания сервисов Connect (KitsulanWeb.Connect.Service).
  locals_without_parens: [rpc: 3, rpc: 4],
  import_deps: [:ecto, :ecto_sql, :phoenix],
  subdirectories: ["priv/*/migrations"],
  inputs: ["*.{ex,exs}", "{config,lib,test}/**/*.{ex,exs}", "priv/*/seeds.exs"]
]
