defmodule HrisWeb.OvertimeLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures

  alias Hris.Attendance
  alias Hris.Overtime

  setup do
    previous = Application.get_env(:hris, :overtime)
    Application.put_env(:hris, :overtime, monthly_cap_minutes: nil)
    on_exit(fn -> Application.put_env(:hris, :overtime, previous) end)
    :ok
  end

  describe "akses" do
    test "tanpa login diarahkan ke login", %{conn: conn} do
      for path <- [~p"/lembur-saya", ~p"/atasan/lembur", ~p"/hr/lembur", ~p"/hr/harian-21"] do
        assert {:error, {:redirect, %{to: redirect}}} = live(conn, path)
        assert redirect == ~p"/users/log-in"
      end
    end

    test "karyawan dan atasan ditolak dari area HR server-side", %{conn: conn} do
      for role <- ["karyawan", "atasan"] do
        conn_role = log_in_user(build_conn(), user_with_role_fixture(role))

        for path <- [~p"/hr/lembur", ~p"/hr/harian-21"] do
          assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn_role, path)
          assert flash["error"] =~ "tidak memiliki izin"
        end
      end

      _ = conn
    end

    test "akun belum terhubung karyawan melihat pesan jelas di Lembur Saya", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))
      {:ok, view, _html} = live(conn, ~p"/lembur-saya")
      assert has_element?(view, "#no-employee-record")
    end
  end

  describe "Lembur Saya (FR-05)" do
    test "karyawan mengajukan lembur dan melihat status menunggu atasan", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      conn = log_in_user(conn, employee_user)

      {:ok, view, _html} = live(conn, ~p"/lembur-saya")
      assert has_element?(view, "#overtime-form")
      assert has_element?(view, "#cap-not-configured-note")

      today = Attendance.jakarta_today()

      view
      |> form("#overtime-form", %{
        overtime: %{
          start_date: Date.to_iso8601(today),
          start_time: "16:00",
          end_date: Date.to_iso8601(today),
          end_time: "18:00",
          reason: "Mengejar target produksi",
          rate_mode: "per_jam",
          day_type: "biasa"
        }
      })
      |> render_submit()

      assert has_element?(view, "#overtime-empty") == false
      html = render(view)
      assert html =~ "Menunggu Atasan"
      assert html =~ "Mengejar target produksi"

      assert [%{status: "menunggu_atasan"}] = Overtime.list_for_employee(employee.id)
    end

    test "karyawan Harian mode tarif terkunci flat", %{conn: conn} do
      %{employee_user: employee_user} =
        supervisor_and_employee(%{employee: %{status: "harian"}})

      conn = log_in_user(conn, employee_user)
      {:ok, view, html} = live(conn, ~p"/lembur-saya")
      assert has_element?(view, "#harian-flat-note")
      assert html =~ "flat per jam"
    end

    test "hanya pengajuan sendiri yang tampil", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      %{employee: other_employee} = supervisor_and_employee()

      _own = overtime_request_fixture(employee, %{reason: "Lembur saya sendiri"})

      _other =
        overtime_request_fixture(other_employee, %{
          reason: "Lembur orang lain",
          planned_start_at: jakarta_utc(~D[2026-12-16], ~T[16:00:00]),
          planned_end_at: jakarta_utc(~D[2026-12-16], ~T[18:00:00])
        })

      conn = log_in_user(conn, employee_user)
      {:ok, _view, html} = live(conn, ~p"/lembur-saya")
      assert html =~ "Lembur saya sendiri"
      refute html =~ "Lembur orang lain"
    end
  end

  describe "antrean atasan → HR (UAT-04)" do
    test "atasan menyetujui, HR menyetujui; atasan lain tidak melihat antrean", %{conn: conn} do
      %{
        supervisor: _supervisor,
        supervisor_user: supervisor_user,
        employee: employee
      } = supervisor_and_employee()

      %{supervisor_user: other_supervisor_user} = supervisor_and_employee()
      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)

      # Atasan lain: antrean kosong.
      conn_other = log_in_user(build_conn(), other_supervisor_user)
      {:ok, other_view, _html} = live(conn_other, ~p"/atasan/lembur")
      assert has_element?(other_view, "#supervisor-queue-empty")
      refute has_element?(other_view, "#overtime-request-#{request.id}")

      # HR belum melihatnya di antrean tahap 2.
      conn_hr = log_in_user(build_conn(), hr_user)
      {:ok, hr_view, _html} = live(conn_hr, ~p"/hr/lembur")
      assert has_element?(hr_view, "#hr-queue-empty")

      # Atasan langsung menyetujui.
      conn_supervisor = log_in_user(conn, supervisor_user)
      {:ok, supervisor_view, _html} = live(conn_supervisor, ~p"/atasan/lembur")
      assert has_element?(supervisor_view, "#overtime-request-#{request.id}")

      supervisor_view
      |> element("#approve-overtime-#{request.id}")
      |> render_click()

      assert has_element?(supervisor_view, "#supervisor-queue-empty")

      # Sekarang masuk antrean HR, lalu disetujui HR.
      {:ok, hr_view, _html} = live(log_in_user(build_conn(), hr_user), ~p"/hr/lembur")
      assert has_element?(hr_view, "#overtime-request-#{request.id}")

      hr_view
      |> element("#approve-overtime-#{request.id}")
      |> render_click()

      assert has_element?(hr_view, "#hr-queue-empty")
      assert Overtime.get_request!(request.id).status == "disetujui"
    end

    test "ditolak atasan tidak sampai ke HR", %{conn: conn} do
      %{supervisor_user: supervisor_user, employee: employee} = supervisor_and_employee()
      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)

      conn_supervisor = log_in_user(conn, supervisor_user)
      {:ok, supervisor_view, _html} = live(conn_supervisor, ~p"/atasan/lembur")

      supervisor_view
      |> form("#reject-overtime-form-#{request.id}", %{
        request_id: request.id,
        rejection_reason: "Stok cukup"
      })
      |> render_submit()

      assert Overtime.get_request!(request.id).status == "ditolak"

      {:ok, hr_view, _html} = live(log_in_user(build_conn(), hr_user), ~p"/hr/lembur")
      assert has_element?(hr_view, "#hr-queue-empty")
    end

    test "tanpa atasan tampil penanda di antrean HR", %{conn: conn} do
      employee = employee_fixture(%{name: "Tanpa Atasan"})
      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)

      conn = log_in_user(conn, hr_user)
      {:ok, view, html} = live(conn, ~p"/hr/lembur")
      assert has_element?(view, "#overtime-request-#{request.id}")
      assert html =~ "Tanpa atasan"
      assert has_element?(view, "#cap-not-configured-warning")

      # Kartu mobile riwayat pengajuan (filter bulan fixture eksplisit).
      view
      |> form("#overtime-filter",
        filter: %{status: "", month: "2026-12", department_id: ""}
      )
      |> render_change()

      assert has_element?(view, "#overtime-history-mobile-#{request.id}")
    end
  end

  describe "panel 21 hari (FR-01e)" do
    test "badge mendekati/melewati/risiko tampil dari absensi", %{conn: conn} do
      today = Attendance.jakarta_today()
      current_month = Date.beginning_of_month(today)
      previous_month = current_month |> Date.add(-1) |> Date.beginning_of_month()

      approaching = employee_fixture(%{name: "Harian Mendekati", status: "harian"})

      attendance_days_fixture(
        approaching,
        month_days(current_month.year, current_month.month, 17)
      )

      risk = employee_fixture(%{name: "Harian Risiko", status: "harian"})
      attendance_days_fixture(risk, month_days(current_month.year, current_month.month, 21))
      attendance_days_fixture(risk, month_days(previous_month.year, previous_month.month, 21))

      %{hr_user: hr_user} = hr_user_and_employee()
      conn = log_in_user(conn, hr_user)

      {:ok, view, html} = live(conn, ~p"/hr/harian-21")
      assert has_element?(view, "#daily-monitoring")
      assert has_element?(view, "#monitoring-level-#{approaching.id}")
      assert has_element?(view, "#monitoring-level-#{risk.id}")
      assert html =~ "Mendekati batas"
      assert html =~ "Risiko konversi PKWTT"
      assert html =~ "17 hari"
      assert html =~ "21 hari"
    end
  end
end
