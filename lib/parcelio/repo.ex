defmodule Parcelio.Repo do
  use Ecto.Repo,
    otp_app: :parcelio,
    adapter: Ecto.Adapters.SQLite3
end
