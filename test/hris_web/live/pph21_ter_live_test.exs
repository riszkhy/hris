defmodule HrisWeb.Pph21TerLiveTest do
  @moduledoc """
  Sprint 19 FR-17 layar: data pajak halaman karyawan gate
  payroll.tax (UAT-33), panel kelengkapan, rincian slip HR +
  karyawan Desember pengembalian (UAT-34), ekspor PPh 21 teraudit
  dan ditolak tanpa reports.export_payroll.
  """
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.{Authorization, Payroll, Reports, Roles, Setting}

  defp hr_conn(conn) do
    %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
    salary_config_fixture(hr_employee)
    {log_in_user(conn, hr_user), hr_user}
  end

  test "HR mengisi data pajak di halaman karyawan; tanpa payroll.tax bagian pajak tidak tampil",
       %{conn: conn} do
    {conn, _hr_user} = hr_conn(conn)
    employee = employee_fixture(%{name: "Karyawan Pajak UI"})
    year = Hris.Attendance.jakarta_today().year

    {:ok, view, _html} = live(conn, ~p"/hr/karyawan/#{employee.id}")
    assert has_element?(view, "#employee-tax")
    assert has_element?(view, "#tax-profile-empty")

    view
    |> form("#tax-profile-form",
      tax_profile: %{
        "tax_year" => to_string(year),
        "ptkp_status" => "k1",
        "tax_class" => "pegawai_tetap",
        "npwp_status" => "valid"
      }
    )
    |> render_submit()

    assert has_element?(view, "#tax-profile-#{year}")
    assert render(view) =~ "K/1"
    assert Payroll.get_tax_profile(employee.id, year).ptkp_status == "k1"

    # Role custom hanya employees.view: halaman karyawan bisa
    # dibuka, data pajak tidak tampil sama sekali.
    admin = user_with_role_fixture("system_admin")

    {:ok, custom} =
      Setting.create_role(admin, %{"name" => "Lihat Karyawan Saja", "slug" => "lihat_karyawan"})

    {:ok, _} = Setting.set_role_permissions(admin, custom, ["employees.view"])
    viewer = user_with_role_fixture("lihat_karyawan")
    refute Authorization.can?(viewer, "payroll.tax")

    conn_viewer = log_in_user(build_conn(), viewer)
    {:ok, view2, html2} = live(conn_viewer, ~p"/hr/karyawan/#{employee.id}")
    refute has_element?(view2, "#employee-tax")
    refute html2 =~ "Data Pajak"
  end

  test "panel kelengkapan payroll menagih profil kosong", %{conn: conn} do
    {conn, _hr_user} = hr_conn(conn)
    employee = employee_fixture(%{name: "Belum Ada Profil"})
    salary_config_fixture(employee, %{tax_profile: false})
    year = Hris.Attendance.jakarta_today().year
    tax_profile_fixture(employee, year + 1)

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian")
    assert has_element?(view, "#tax-completeness-panel")
    assert has_element?(view, "#tax-missing-profile")
    assert render(view) =~ "Belum Ada Profil"
    assert has_element?(view, "#pph21-status")
  end

  test "Desember pengembalian: rincian HR + slip karyawan + tombol ekspor PPh 21", %{
    conn: conn
  } do
    put_payroll_config(bpjs_for_probation: false)
    {conn, hr_user} = hr_conn(conn)

    employee_user = user_with_role_fixture("karyawan")

    employee =
      employee_fixture(%{
        status: "tetap",
        probation_until: ~D[2027-12-31],
        name: "Kelebihan Potong",
        user_id: employee_user.id
      })

    salary_config_fixture(employee, %{
      basic_salary: 10_000_000,
      allowance: 0,
      meal_daily_rate: 0,
      transport_daily_rate: 0
    })

    tax_profile_fixture(employee, 2026, %{
      "ptkp_status" => "k0",
      "opening_gross" => 110_000_000,
      "opening_pph21" => 3_000_000,
      "opening_employee_contributions" => 1_200_000,
      "opening_months" => 11,
      "opening_source" => "catatan perusahaan"
    })

    {:ok, run} = Payroll.create_run(2026, 12, hr_user)
    {:ok, _} = Payroll.generate_payslips(run, hr_user)
    slip = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))
    assert slip.pph21_amount == -285_000

    {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run}")
    assert has_element?(view, "#pph21-refund-reminder")
    assert has_element?(view, "#unduh-laporan-pph21")

    view |> element("#select-payslip-#{slip.id}") |> render_click()
    assert has_element?(view, "#hr-pph21-detail")
    assert has_element?(view, "#hr-pph21-detail-annual")
    assert render(view) =~ "Pengembalian PPh 21"

    {:ok, _} = publish_via_approval!(run, hr_user)

    conn_employee = log_in_user(build_conn(), employee_user)
    {:ok, view2, html2} = live(conn_employee, ~p"/slip-gaji-saya")
    assert has_element?(view2, "#pph21-detail")
    assert html2 =~ "Pengembalian PPh 21"
    assert html2 =~ "Hitung ulang setahun"
  end

  test "ekspor pph21 teraudit; tanpa reports.export_payroll ditolak", %{conn: conn} do
    {conn, hr_user} = hr_conn(conn)
    {:ok, run} = Payroll.create_run(2026, 11, hr_user)
    {:ok, _} = Payroll.generate_payslips(run, hr_user)

    conn =
      get(conn, "/hr/laporan/pph21?format=xlsx&run_id=#{run.id}")

    assert response_content_type(conn, :xlsx) =~ "spreadsheetml"
    assert conn.status == 200

    logs = Reports.list_export_logs(10)
    assert Enum.any?(logs, &(&1.report == "pph21_bpa1" and &1.actor_id == hr_user.id))
    assert Enum.any?(logs, &(&1.report == "pph21" and &1.actor_id == hr_user.id))

    # User payroll.view saja tanpa export payroll ditolak server.
    admin = user_with_role_fixture("system_admin")
    Roles.seed_builtin!()

    {:ok, custom} =
      Setting.create_role(admin, %{"name" => "Lihat Payroll Saja", "slug" => "lihat_payroll"})

    {:ok, _} = Setting.set_role_permissions(admin, custom, ["payroll.view", "reports.export"])
    viewer = user_with_role_fixture("lihat_payroll")

    conn_viewer =
      build_conn()
      |> log_in_user(viewer)
      |> get("/hr/laporan/pph21?format=xlsx&run_id=#{run.id}")

    assert conn_viewer.status in [302, 403]
  end
end
