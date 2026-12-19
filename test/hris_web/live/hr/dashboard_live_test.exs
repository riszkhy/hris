defmodule HrisWeb.Hr.DashboardLiveTest do
  use HrisWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures

  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Attendance.Correction
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Repo

  defp insert_attendance!(employee, date, status) do
    Repo.insert!(%AttendanceRecord{
      employee_id: employee.id,
      attendance_date: date,
      check_in_at: DateTime.new!(date, ~T[00:05:00], "Etc/UTC"),
      status: status
    })
  end

  test "HR melihat KPI dari data asli di /hr", %{conn: conn} do
    today = Attendance.jakarta_today()
    hadir = employee_fixture(%{name: "Hadir Tepat"})
    terlambat = employee_fixture(%{name: "Hadir Terlambat"})
    _nonaktif = employee_fixture(%{name: "Nonaktif", active: false})

    insert_attendance!(hadir, today, "tepat_waktu")
    insert_attendance!(terlambat, today, "terlambat")
    # Kemarin tidak ikut hadir hari ini.
    insert_attendance!(hadir, Date.add(today, -1), "tepat_waktu")

    Repo.insert!(%OvertimeRequest{
      employee_id: hadir.id,
      planned_start_at: DateTime.new!(today, ~T[10:00:00], "Etc/UTC"),
      planned_end_at: DateTime.new!(today, ~T[12:00:00], "Etc/UTC"),
      reason: "Lembur uji",
      status: "menunggu_hr"
    })

    Repo.insert!(%LeaveRequest{
      employee_id: hadir.id,
      leave_type: "tahunan",
      start_date: Date.add(today, 7),
      end_date: Date.add(today, 7),
      days: 1,
      reason: "Cuti uji",
      status: "menunggu_hr"
    })

    Repo.insert!(%Correction{
      employee_id: terlambat.id,
      attendance_date: Date.add(today, -1),
      requested_check_in_at: DateTime.new!(Date.add(today, -1), ~T[00:05:00], "Etc/UTC"),
      reason: "Lupa check-in",
      status: "diajukan"
    })

    conn = log_in_user(conn, user_with_role_fixture("hr"))
    {:ok, view, html} = live(conn, ~p"/hr")

    assert html =~ "Dashboard HR"
    assert has_element?(view, "#app-sidebar")
    # Sidebar menyatu panel + bisa di-collapse (19 Des 2026).
    assert has_element?(view, "#app-panel #app-sidebar")

    assert has_element?(
             view,
             "#sidebar-toggle[aria-expanded='true'][aria-controls='app-sidebar']"
           )

    assert has_element?(view, "#app-sidebar .sidebar-label", "Karyawan")
    # Hierarki judul global: H1 halaman jelas di atas H2/subtitle.
    assert has_element?(view, "h1.text-2xl.sm\\:text-3xl", "Dashboard HR")
    assert has_element?(view, "#kpi-karyawan-aktif", "2")
    assert has_element?(view, "#kpi-hadir-hari-ini", "2")
    assert has_element?(view, "#kpi-terlambat-hari-ini", "1")
    assert has_element?(view, "#kpi-antrean-persetujuan", "3")
    assert has_element?(view, "#dashboard-harian-21")
  end

  test "karyawan dan atasan ditolak dari dashboard HR", %{conn: conn} do
    for role <- ["karyawan", "atasan"] do
      conn = log_in_user(conn, user_with_role_fixture(role))

      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/hr")
    end
  end

  test "HR dari pintu masuk diarahkan ke dashboard, karyawan ke Beranda Saya", %{conn: conn} do
    conn_hr = log_in_user(conn, user_with_role_fixture("hr"))
    assert redirected_to(get(conn_hr, ~p"/")) == ~p"/hr"

    conn_karyawan = log_in_user(build_conn(), user_with_role_fixture("karyawan"))
    assert redirected_to(get(conn_karyawan, ~p"/")) == ~p"/beranda-saya"
  end
end
