defmodule HrisWeb.PwaControllerTest do
  use HrisWeb.ConnCase, async: true

  test "manifest disajikan publik dengan content type dan no-cache", %{conn: conn} do
    conn = get(conn, ~p"/manifest.webmanifest")

    assert response_content_type(conn, :json) =~ "application/manifest+json"
    assert get_resp_header(conn, "cache-control") == ["no-cache"]

    manifest = Jason.decode!(response(conn, 200))
    assert manifest["name"] == "HRIS"
    assert manifest["start_url"] == "/beranda-saya"
    assert manifest["display"] == "standalone"
    assert manifest["theme_color"] == "#0b3d2e"

    sizes = Enum.map(manifest["icons"], & &1["sizes"])
    assert "192x192" in sizes
    assert "512x512" in sizes
  end

  test "service worker disajikan dengan scope root dan no-cache", %{conn: conn} do
    conn = get(conn, ~p"/sw.js")

    assert response_content_type(conn, :js) =~ "text/javascript"
    assert get_resp_header(conn, "cache-control") == ["no-cache"]
    assert get_resp_header(conn, "service-worker-allowed") == ["/"]

    body = response(conn, 200)
    # Hanya shell statis yang di-precache; HTML terautentikasi tidak
    # pernah di-cache dan check-in offline tidak dijanjikan.
    assert body =~ "/offline"
    assert body =~ "network-first" or body =~ "navigate"
    refute body =~ "/beranda-saya"
    refute body =~ "/absensi-saya"
  end

  test "halaman offline jujur soal check-in offline belum tersedia", %{conn: conn} do
    conn = get(conn, ~p"/offline")

    assert response_content_type(conn, :html) =~ "text/html"
    body = response(conn, 200)
    assert body =~ "Tidak ada koneksi"
    assert body =~ "offline"
  end

  test "ikon PWA ada sebagai static file", %{conn: conn} do
    for path <- [
          "/images/icons/icon-192.png",
          "/images/icons/icon-512.png",
          "/images/icons/icon-maskable-512.png",
          "/images/icons/apple-touch-icon.png"
        ] do
      conn = get(conn, path)
      assert response(conn, 200)
      assert response_content_type(conn, :png) =~ "image/png"
    end
  end
end
