defmodule HrisWeb.ReportExportControllerTest do
  use HrisWeb.ConnCase, async: false

  import Hris.EmployeesFixtures
  import Hris.PayrollFixtures

  alias Hris.{Payroll, Repo, Setting}
  alias Hris.Reports.ExportLog

  defp log_in(conn, user), do: log_in_user(conn, user)

  defp custom_user(permissions) do
    admin = user_with_role_fixture("system_admin")
    slug = "custom_#{System.unique_integer([:positive])}"
    {:ok, role} = Setting.create_role(admin, %{"name" => slug, "slug" => slug})
    {:ok, _role} = Setting.set_role_permissions(admin, role, permissions)
    user_with_role_fixture(slug)
  end

  test "belum login diarahkan login (UAT-13)", %{conn: conn} do
    conn = get(conn, ~p"/hr/laporan/absensi?format=csv")
    assert redirected_to(conn) =~ "/users/log-in"
  end

  test "role hanya attendance.view ditolak unduh langsung URL (UAT-13)", %{conn: conn} do
    user = custom_user(["attendance.view"])
    conn = conn |> log_in(user) |> get(~p"/hr/laporan/absensi?format=csv")
    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "tidak memiliki izin"
    assert Repo.aggregate(ExportLog, :count) == 0
  end

  test "HR unduh CSV karyawan: header, no-store, audit tertulis", %{conn: conn} do
    employee_fixture(%{name: "Karyawan Unduh"})
    hr = user_with_role_fixture("hr")

    conn = conn |> log_in(hr) |> get(~p"/hr/laporan/karyawan?format=csv")

    assert response_content_type(conn, :csv) =~ "text/csv"
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "attachment; filename=\"hris-karyawan-"
    assert response(conn, 200) =~ "Karyawan Unduh"

    assert [%ExportLog{} = log] = Repo.all(ExportLog)
    assert log.actor_id == hr.id
    assert log.report == "karyawan"
    assert log.row_count == 1
  end

  test "payroll hanya reports.export_payroll (UAT-14)", %{conn: conn} do
    employee = employee_fixture()
    salary_config_fixture(employee)
    {:ok, run} = Payroll.create_run(2026, 12, nil)
    {:ok, _run} = Payroll.generate_payslips(run, nil)
    path = "/hr/laporan/payroll?format=xlsx&run_id=#{run.id}"

    export_only = custom_user(["reports.export", "payroll.view"])
    conn2 = build_conn() |> log_in(export_only) |> get(path)
    assert redirected_to(conn2) == "/"
    assert Repo.aggregate(ExportLog, :count) == 0

    payroll_exporter = custom_user(["reports.export_payroll"])
    conn3 = build_conn() |> log_in(payroll_exporter) |> get(path)
    assert response(conn3, 200) |> binary_part(0, 2) == "PK"

    logs = Repo.all(ExportLog)
    assert Enum.sort(Enum.map(logs, & &1.report)) == ["payroll", "payroll_belum_ada_slip"]
    assert Enum.find(logs, &(&1.report == "payroll")).row_count == 1
    _ = conn
  end

  test "report tidak dikenal 404, format/filter tidak valid kembali ke layar sumber", %{
    conn: conn
  } do
    hr = user_with_role_fixture("hr")
    conn = log_in(conn, hr)

    assert response(get(conn, ~p"/hr/laporan/tidak-ada?format=csv"), 404)

    conn2 = get(build_conn() |> log_in(hr), ~p"/hr/laporan/absensi?format=docx")
    assert redirected_to(conn2) == "/hr/absensi"

    conn3 =
      get(
        build_conn() |> log_in(hr),
        "/hr/laporan/lembur?format=xlsx&month=2026-13"
      )

    assert redirected_to(conn3) == "/hr/lembur"
    assert Phoenix.Flash.get(conn3.assigns.flash, :error) =~ "Bulan tidak valid"
  end
end
