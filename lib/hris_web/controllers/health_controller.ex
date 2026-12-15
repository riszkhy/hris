defmodule HrisWeb.HealthController do
  @moduledoc """
  Health check untuk Fly.io (Sprint 8, persiapan deploy).

  Publik tanpa login dan tanpa data apa pun selain status: `200
  {"status":"ok"}` bila aplikasi hidup dan database menjawab query
  ringan, `503 {"status":"error"}` bila database tidak menjawab.
  Dikecualikan dari `force_ssl` di `config/prod.exs` supaya health
  check internal Fly (HTTP) tidak dijawab redirect.
  """
  use HrisWeb, :controller

  def show(conn, _params) do
    if database_ok?() do
      json(conn, %{status: "ok"})
    else
      conn
      |> put_status(:service_unavailable)
      |> json(%{status: "error"})
    end
  end

  defp database_ok? do
    match?({:ok, _}, Ecto.Adapters.SQL.query(Hris.Repo, "SELECT 1", []))
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end
end
