defmodule HrisWeb.PageControllerTest do
  use HrisWeb.ConnCase

  import Hris.EmployeesFixtures

  test "GET / tanpa login diarahkan ke log in", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/users/log-in"
  end

  test "GET / sudah login diarahkan ke Beranda Saya", %{conn: conn} do
    conn = log_in_user(conn, user_with_role_fixture("karyawan"))
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/beranda-saya"
  end
end
