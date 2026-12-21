defmodule HrisWeb.ReportExportUiTest do
  @moduledoc """
  UI export/laporan Sprint 11 (FR-09): tombol "Unduh Laporan" di enam
  layar sumber hanya tampil dengan permission export-nya, membawa
  filter layar saat itu, plus filter layar baru (rentang absensi/cuti,
  tahun saldo, keaktifan karyawan, departemen Harian 21) dan daftar
  audit unduhan di Setting.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures

  alias Hris.Attendance
  alias Hris.Payroll
  alias Hris.Setting

  # Pengguna role custom dengan permission persis seperti diberikan.
  defp user_with_permissions(permissions) do
    admin = user_with_role_fixture("system_admin")
    slug = "export_ui_#{System.unique_integer([:positive])}"

    {:ok, role} = Setting.create_role(admin, %{"name" => "Export UI", "slug" => slug})
    {:ok, _role} = Setting.set_role_permissions(admin, role, permissions)

    user_with_role_fixture(slug)
  end

  describe "absensi" do
    test "HR melihat tombol unduh membawa rentang bawaan hari ini", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/absensi")

      today = Date.to_iso8601(Attendance.jakarta_today())

      assert has_element?(view, "#unduh-laporan-absensi")
      assert has_element?(view, "#unduh-laporan-absensi-csv")
      assert has_element?(view, "#unduh-laporan-absensi-xlsx")
      assert has_element?(view, "#unduh-laporan-absensi-pdf")
      assert html =~ "/hr/laporan/absensi?format=csv"
      assert html =~ "date_from=#{today}"
      assert html =~ "date_to=#{today}"
    end

    test "tombol hanya tampil dengan reports.export, bukan attendance.view saja",
         %{conn: conn} do
      conn_view = log_in_user(conn, user_with_permissions(["attendance.view"]))
      {:ok, view, _html} = live(conn_view, ~p"/hr/absensi")
      refute has_element?(view, "#unduh-laporan-absensi")

      conn_export =
        log_in_user(build_conn(), user_with_permissions(["attendance.view", "reports.export"]))

      {:ok, view, _html} = live(conn_export, ~p"/hr/absensi")
      assert has_element?(view, "#unduh-laporan-absensi")
    end

    test "filter rentang tanggal menyaring rekap layar", %{conn: conn} do
      %{employee: employee_a} = employee_with_pagi_shift(%{employee: %{name: "Rentang Awal"}})
      %{employee: employee_b} = employee_with_pagi_shift(%{employee: %{name: "Rentang Akhir"}})

      check_in_fixture(employee_a)
      check_in_fixture(employee_b, %{now: jakarta_utc(~D[2026-12-15], ~T[07:05:00])})

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, _html} = live(conn, ~p"/hr/absensi")

      html =
        view
        |> form("#recap-filter",
          filter: %{
            date_from: "2026-12-14",
            date_to: "2026-12-14",
            search: "",
            department_id: "",
            status: ""
          }
        )
        |> render_change()

      assert html =~ "Rentang Awal"
      refute html =~ "Rentang Akhir"
      assert html =~ "date_from=2026-12-14"
      assert html =~ "date_to=2026-12-14"

      html =
        view
        |> form("#recap-filter",
          filter: %{
            date_from: "2026-12-14",
            date_to: "2026-12-15",
            search: "",
            department_id: "",
            status: ""
          }
        )
        |> render_change()

      assert html =~ "Rentang Awal"
      assert html =~ "Rentang Akhir"
    end
  end

  describe "lembur dan cuti (dataset ganda)" do
    test "HR melihat dua pilihan CSV berlabel dataset di lembur", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/lembur")

      assert has_element?(view, "#unduh-laporan-lembur")
      assert has_element?(view, "#unduh-laporan-lembur-csv-pengajuan")
      assert has_element?(view, "#unduh-laporan-lembur-csv-ringkasan")
      assert has_element?(view, "#unduh-laporan-lembur-xlsx")
      assert has_element?(view, "#unduh-laporan-lembur-pdf")
      assert html =~ "dataset=pengajuan"
      assert html =~ "dataset=ringkasan"
      assert html =~ "PDF ringkas"
    end

    test "cuti: dua CSV, filter rentang + tahun saldo ikut terbawa", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, html} = live(conn, ~p"/hr/cuti")

      assert has_element?(view, "#unduh-laporan-cuti-csv-pengajuan")
      assert has_element?(view, "#unduh-laporan-cuti-csv-saldo")
      assert html =~ "PDF ringkas"

      html =
        view
        |> form("#leave-filter-form",
          filters: %{date_from: "2026-12-01", date_to: "2026-12-31", year: "2026"}
        )
        |> render_change()

      assert html =~ "date_from=2026-12-01"
      assert html =~ "date_to=2026-12-31"
      assert html =~ "year=2026"
    end
  end

  describe "karyawan dan harian 21" do
    test "filter keaktifan menyaring layar dan ikut ke tautan unduh", %{conn: conn} do
      employee_fixture(%{name: "Masih Aktif"})
      employee_fixture(%{name: "Sudah Nonaktif", active: false})

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, _html} = live(conn, ~p"/hr/karyawan")
      assert has_element?(view, "#unduh-laporan-karyawan")

      html =
        view
        |> form("#employee-filter",
          filter: %{search: "", status: "", department_id: "", active: "false"}
        )
        |> render_change()

      assert html =~ "Sudah Nonaktif"
      refute html =~ "Masih Aktif"
      assert html =~ "active=false"
    end

    test "filter departemen Harian 21 menyaring panel dan ikut ke tautan", %{conn: conn} do
      department = department_fixture()
      other_department = department_fixture()

      employee_fixture(%{
        name: "Harian Departemen Ini",
        status: "harian",
        department_id: department.id
      })

      employee_fixture(%{
        name: "Harian Departemen Lain",
        status: "harian",
        department_id: other_department.id
      })

      conn = log_in_user(conn, user_with_role_fixture("hr"))
      {:ok, view, _html} = live(conn, ~p"/hr/harian-21")
      assert has_element?(view, "#unduh-laporan-harian21")

      html =
        view
        |> form("#daily-monitoring-filter",
          filter: %{department_id: to_string(department.id)}
        )
        |> render_change()

      assert html =~ "Harian Departemen Ini"
      refute html =~ "Harian Departemen Lain"
      assert html =~ "/hr/laporan/harian21?format=csv"
      assert html =~ "department_id=#{department.id}"
      assert html =~ "month="
    end
  end

  describe "payroll" do
    test "tombol payroll menuntut reports.export_payroll, bukan reports.export",
         %{conn: conn} do
      hr_user = user_with_role_fixture("hr")
      {:ok, run} = Payroll.create_run(2026, 11, hr_user)

      conn_export = log_in_user(conn, user_with_permissions(["payroll.view", "reports.export"]))
      {:ok, view, _html} = live(conn_export, ~p"/hr/penggajian/#{run}")
      refute has_element?(view, "#unduh-laporan-payroll")

      conn_payroll =
        log_in_user(
          build_conn(),
          user_with_permissions(["payroll.view", "reports.export_payroll"])
        )

      {:ok, view, html} = live(conn_payroll, ~p"/hr/penggajian/#{run}")

      assert has_element?(view, "#unduh-laporan-payroll")
      assert has_element?(view, "#unduh-laporan-payroll-csv-slip")
      assert has_element?(view, "#unduh-laporan-payroll-csv-belum_ada_slip")
      assert has_element?(view, "#payroll-export-department")
      assert html =~ "run_id=#{run.id}"
      assert html =~ "PDF ringkasan saja"
    end
  end

  describe "setting audit" do
    test "tab Audit menampilkan bagian Unduhan Laporan", %{conn: conn} do
      conn = log_in_user(conn, user_with_role_fixture("system_admin"))
      {:ok, view, html} = live(conn, ~p"/setting/audit")

      assert html =~ "Audit perubahan Setting"
      assert html =~ "Unduhan Laporan"
      assert has_element?(view, "#export-logs-empty")
    end
  end
end
