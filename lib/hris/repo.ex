defmodule Hris.Repo do
  use Ecto.Repo,
    otp_app: :hris,
    adapter: Ecto.Adapters.Postgres
end
