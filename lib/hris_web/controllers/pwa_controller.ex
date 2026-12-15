defmodule HrisWeb.PwaController do
  @moduledoc """
  Berkas PWA (Sprint 6, FR-08): manifest, service worker, dan halaman
  offline. Disajikan lewat controller (bukan Plug.Static) supaya
  header cache-nya benar: service worker dan manifest tidak boleh
  ter-cache lama di browser, dan service worker boleh mengontrol
  scope `/`. Isi berkas statis di `priv/static/pwa/`, tanpa data user,
  jadi rute ini publik (tanpa login).
  """
  use HrisWeb, :controller

  def manifest(conn, _params) do
    serve(conn, "manifest.webmanifest", "application/manifest+json")
  end

  def service_worker(conn, _params) do
    conn
    |> put_resp_header("service-worker-allowed", "/")
    |> serve("sw.js", "text/javascript")
  end

  def offline(conn, _params) do
    serve(conn, "offline.html", "text/html")
  end

  defp serve(conn, filename, content_type) do
    path = Application.app_dir(:hris, ["priv", "static", "pwa", filename])

    conn
    |> put_resp_content_type(content_type)
    |> put_resp_header("cache-control", "no-cache")
    |> send_file(200, path)
  end
end
