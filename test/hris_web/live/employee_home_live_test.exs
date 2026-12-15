defmodule HrisWeb.EmployeeHomeLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures

  import Hris.OvertimeFixtures,
    only: [supervisor_and_employee: 0, hr_user_and_employee: 0, overtime_request_fixture: 1]

  import Hris.SchedulingFixtures

  alias Hris.Leave

  @employee_paths [
    "/beranda-saya",
    "/profil-saya",
    "/absensi-saya",
    "/shift-saya",
    "/cuti-saya",
    "/slip-gaji-saya"
  ]

  describe "akses" do
    test "tanpa login semua menu karyawan diarahkan ke login", %{conn: conn} do
      for path <- @employee_paths do
        assert {:error, {:redirect, %{to: redirect}}} = live(conn, path)
        assert redirect == ~p"/users/log-in"
      end
    end

    test "akun belum terhubung melihat pesan jelas di beranda/profil/slip", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("karyawan"))

      for path <- [~p"/beranda-saya", ~p"/profil-saya", ~p"/slip-gaji-saya"] do
        {:ok, view, _html} = live(conn, path)
        assert has_element?(view, "#no-employee-record")
      end
    end
  end

  describe "Beranda Saya (FR-08)" do
    test "shift hari ini, status check-in, saldo, dan pengajuan menunggu tampil", %{conn: conn} do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()
      shift = shift_fixture(%{name: "Pagi Uji"})
      assignment_fixture(%{employee: employee, shift: shift})
      overtime_request_fixture(employee)
      leave_request_fixture(employee)

      conn = log_in_user(conn, employee_user)
      {:ok, view, html} = live(conn, ~p"/beranda-saya")

      assert has_element?(view, "#today-card")
      assert html =~ "Pagi Uji"
      assert html =~ "Belum Check-in"
      assert has_element?(view, "#quick-check-in")
      assert has_element?(view, "#leave-balance-total")
      assert html =~ "12 hari"
      assert html =~ "Menunggu Atasan"
      assert has_element?(view, "#pwa-install-card")
      assert has_element?(view, "#employee-bottom-nav")
    end

    test "tanpa shift dan tanpa pengajuan menunggu tampil jujur", %{conn: conn} do
      %{employee_user: employee_user} = supervisor_and_employee()
      conn = log_in_user(conn, employee_user)

      {:ok, view, html} = live(conn, ~p"/beranda-saya")
      assert html =~ "Belum ada shift aktif hari ini"
      assert has_element?(view, "#no-pending-requests")
    end

    test "karyawan harian: saldo cuti tampil TBD, bukan angka karangan", %{conn: conn} do
      user = user_with_role_fixture("karyawan")
      employee_fixture(%{status: "harian", user_id: user.id})
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/beranda-saya")
      assert has_element?(view, "#leave-balance-tbd")
      assert html =~ "OI-09"
    end
  end

  describe "Profil Saya & Slip Gaji Saya (FR-08)" do
    test "profil hanya baca: data sendiri tampil, tanpa field gaji", %{conn: conn} do
      %{employee: employee, employee_user: employee_user, supervisor: supervisor} =
        supervisor_and_employee()

      conn = log_in_user(conn, employee_user)
      {:ok, view, html} = live(conn, ~p"/profil-saya")

      assert has_element?(view, "#my-profile")
      assert html =~ employee.name
      assert html =~ employee.employee_code
      assert html =~ supervisor.name
      refute html =~ "Gaji pokok"
    end

    test "probation tampil untuk calon Tetap, kontrak tampil tanpa probation", %{conn: conn} do
      user = user_with_role_fixture("karyawan")

      employee_fixture(%{
        status: "tetap",
        user_id: user.id,
        probation_until: Date.add(Hris.Attendance.jakarta_today(), 30)
      })

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/profil-saya")
      assert has_element?(view, "#profile-probation")
      refute has_element?(view, "#profile-contract")
    end

    test "slip gaji kosong jujur tanpa angka sebelum payroll terbit", %{conn: conn} do
      %{employee_user: employee_user} = supervisor_and_employee()
      conn = log_in_user(conn, employee_user)

      {:ok, view, html} = live(conn, ~p"/slip-gaji-saya")
      assert has_element?(view, "#no-payslips")
      assert html =~ "Belum ada slip gaji terbit"
      refute html =~ ~r/Rp\s*\d/
    end
  end

  describe "UAT-09: karyawan A tidak melihat data karyawan B" do
    test "semua menu karyawan hanya menampilkan data sendiri", %{conn: conn} do
      %{employee: employee_a, employee_user: user_a} = supervisor_and_employee()

      employee_b =
        employee_fixture(%{name: "Karyawan Lain Rahasia", employee_code: "RAHASIA-999"})

      leave_request_fixture(employee_b)
      overtime_request_fixture(employee_b)

      conn = log_in_user(conn, user_a)

      for path <- @employee_paths do
        {:ok, _view, html} = live(conn, path)

        if path in ["/beranda-saya", "/profil-saya", "/shift-saya"] do
          assert html =~ employee_a.name
        end

        refute html =~ "Karyawan Lain Rahasia"
        refute html =~ "RAHASIA-999"
      end
    end
  end

  describe "UAT-10: cuti dari Cuti Saya sinkron ke antrean HR dan kembali" do
    test "pengajuan muncul di /hr/cuti dan keputusan HR terlihat karyawan", %{conn: conn} do
      %{
        employee: employee,
        employee_user: employee_user,
        supervisor: supervisor,
        supervisor_user: supervisor_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      conn_employee = log_in_user(conn, employee_user)
      {:ok, view, _html} = live(conn_employee, ~p"/cuti-saya")

      view
      |> form("#leave-form", %{
        leave: %{
          leave_type: "tahunan",
          start_date: "2027-03-01",
          end_date: "2027-03-02",
          reason: "Keperluan keluarga"
        }
      })
      |> render_submit()

      assert render(view) =~ "Menunggu Atasan"
      [request] = Leave.list_for_employee(employee.id)

      # Tahap 1 atasan, lalu pengajuan masuk antrean HR.
      {:ok, _} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert [%{id: id}] = Leave.list_hr_queue()
      assert id == request.id

      conn_hr = log_in_user(build_conn(), hr_user)
      {:ok, hr_view, hr_html} = live(conn_hr, ~p"/hr/cuti")
      assert hr_html =~ employee.name
      assert has_element?(hr_view, "#approve-leave-#{request.id}")

      hr_view |> element("#approve-leave-#{request.id}") |> render_click()

      {:ok, _view, html} = live(conn_employee, ~p"/cuti-saya")
      assert html =~ "Disetujui"
    end
  end

  describe "navigasi per peran" do
    test "karyawan melihat 6 menu, tidak melihat menu HR/atasan", %{conn: conn} do
      %{employee_user: employee_user} = supervisor_and_employee()
      conn = log_in_user(conn, employee_user)
      {:ok, _view, html} = live(conn, ~p"/beranda-saya")

      for label <- ["Beranda", "Profil", "Absensi", "Shift", "Cuti", "Slip Gaji"] do
        assert html =~ label
      end

      refute html =~ "/hr/karyawan"
      refute html =~ "Lembur Bawahan"
    end

    test "HR melihat menu HR, atasan melihat antrean bawahan", %{conn: conn} do
      %{hr_user: hr_user} = hr_user_and_employee()
      conn_hr = log_in_user(conn, hr_user)
      {:ok, _view, html} = live(conn_hr, ~p"/beranda-saya")
      assert html =~ "/hr/karyawan"
      assert html =~ "Lembur Bawahan"

      %{supervisor_user: supervisor_user} = supervisor_and_employee()
      conn_atasan = log_in_user(build_conn(), supervisor_user)
      {:ok, _view, html} = live(conn_atasan, ~p"/beranda-saya")
      assert html =~ "Lembur Bawahan"
      refute html =~ "/hr/karyawan"
    end
  end
end
