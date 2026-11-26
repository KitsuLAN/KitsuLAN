defmodule Kitsulan.Repo do
  use Ecto.Repo,
    otp_app: :kitsulan,
    adapter: Ecto.Adapters.Postgres
end
