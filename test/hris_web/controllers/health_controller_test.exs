defmodule HrisWeb.HealthControllerTest do
  use HrisWeb.ConnCase, async: true

  test "GET /health publik tanpa login, hanya status", %{conn: conn} do
    conn = get(conn, ~p"/health")

    assert json_response(conn, 200) == %{"status" => "ok"}
  end
end
