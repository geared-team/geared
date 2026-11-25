defmodule Geared.Repo do
  use Ecto.Repo,
    otp_app: :geared,
    adapter: Ecto.Adapters.Postgres
end
