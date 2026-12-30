defmodule HrisWeb.LoanLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Hris.EmployeesFixtures
  import Hris.LoanFixtures, except: [employee_with_user!: 0, employee_with_user!: 1]

  alias Hris.Loans

  defp employee_with_user!(attrs \\ %{}) do
    user = user_with_role_fixture("karyawan")
    employee = employee_fixture(Map.merge(%{user_id: user.id}, attrs))
    {user, employee}
  end

  test "UAT-45 layar: ajukan+simulasi -> periksa -> setujui kedua -> setuju dipotong -> cair aktif",
       %{conn: conn} do
    hr = user_with_role_fixture("hr")
    finance = user_with_role_fixture("finance")
    {supervisor_user, supervisor} = employee_with_user!(%{name: "Atasan Kasbon"})

    {user, employee} =
      employee_with_user!(%{name: "Karyawan Kasbon", supervisor_id: supervisor.id})

    conn = log_in_user(conn, user)
    {:ok, view, html} = live(conn, ~p"/klaim-saya")
    assert html =~ "Klaim &amp; Kasbon Saya" or html =~ "Klaim & Kasbon Saya"
    assert has_element?(view, "#loan-form")
    assert has_element?(view, "#loan-config-unconfigured")
    assert html =~ "belum dikonfigurasi"
    bottom_nav = html |> String.split("employee-bottom-nav") |> List.last()
    assert bottom_nav =~ "grid-cols-6"

    # Simulasi tampil sebelum kirim.
    view
    |> form("#loan-form", %{
      loan: %{
        amount: "1000000",
        tenor_months: "3",
        start_period: "2027-01",
        reason: "Keperluan keluarga live"
      }
    })
    |> render_change()

    assert has_element?(view, "#loan-simulation")
    assert render(view) =~ "333.334"

    view
    |> form("#loan-form", %{
      loan: %{
        amount: "900000",
        tenor_months: "3",
        start_period: "2027-01",
        reason: "Keperluan keluarga live"
      }
    })
    |> render_submit()

    assert render(view) =~ "menunggu pemeriksaan"
    assert [loan] = Loans.list_for_employee(employee.id)
    assert has_element?(view, "#loan-#{loan.id}")

    # Atasan tidak punya akses panel kasbon.
    conn = log_in_user(build_conn(), supervisor_user)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/hr/kasbon")

    # HR memeriksa.
    conn = log_in_user(build_conn(), hr)
    {:ok, hr_view, _html} = live(conn, ~p"/hr/kasbon")
    assert has_element?(hr_view, "#queue-loan-#{loan.id}")
    assert render(hr_view) =~ "Keperluan keluarga live"

    hr_view |> form("#review-loan-form-#{loan.id}") |> render_submit()
    assert Loans.get_loan!(loan.id).status == "menunggu_persetujuan"

    # Pemeriksa yang sama tidak bisa menyetujui kedua.
    hr_view |> form("#approve-loan-form-#{loan.id}") |> render_submit()
    assert render(hr_view) =~ "Pemeriksa tidak bisa menjadi penyetuju kedua"
    assert Loans.get_loan!(loan.id).status == "menunggu_persetujuan"

    # Finance menyetujui kedua.
    conn = log_in_user(build_conn(), finance)
    {:ok, fin_view, _html} = live(conn, ~p"/hr/kasbon")
    fin_view |> form("#approve-loan-form-#{loan.id}") |> render_submit()
    assert Loans.get_loan!(loan.id).status == "menunggu_kesepakatan"

    # Karyawan menyetujui kesepakatan.
    conn = log_in_user(build_conn(), user)
    {:ok, view, _html} = live(conn, ~p"/klaim-saya")
    assert has_element?(view, "#agree-loan-#{loan.id}")
    assert has_element?(view, "#loan-agreement-#{loan.id}")
    view |> form("#agree-loan-form-#{loan.id}") |> render_submit()
    assert Loans.get_loan!(loan.id).status == "siap_cair"

    # HR mencatat pencairan.
    conn = log_in_user(build_conn(), hr)
    {:ok, hr_view, _html} = live(conn, ~p"/hr/kasbon")
    hr_view |> element("#select-disburse-#{loan.id}") |> render_click()

    hr_view
    |> form("#disburse-form-#{loan.id}", %{
      disbursed_on: Date.to_iso8601(Hris.Attendance.jakarta_today()),
      disbursement_method: "transfer"
    })
    |> render_submit()

    loan = Loans.get_loan!(loan.id)
    assert loan.status == "aktif"
    assert loan.outstanding_amount == 900_000
    assert has_element?(hr_view, "#active-loan-#{loan.id}")
    assert has_element?(hr_view, "#capped-installments")
    assert has_element?(hr_view, "#loan-config")
    assert has_element?(hr_view, "#unduh-laporan-kasbon")
  end

  test "panel HR konfigurasi batas + input atas nama + dashboard tanpa nominal per orang", %{
    conn: conn
  } do
    hr = user_with_role_fixture("hr")
    {user, employee} = employee_with_user!(%{name: "Karyawan Atas Nama"})
    _active = active_loan_fixture(user, employee)

    conn = log_in_user(conn, hr)
    {:ok, view, _html} = live(conn, ~p"/hr/kasbon")
    assert has_element?(view, "#loan-config-unconfigured")

    view
    |> form("#config-form", %{
      config: %{
        max_amount: "2000000",
        max_salary_multiple: "",
        max_tenor_months: "12",
        min_tenure_months: "",
        max_active_loans: "",
        agreement_mode: "aplikasi"
      }
    })
    |> render_submit()

    assert Loans.get_config().max_amount == 2_000_000
    refute has_element?(view, "#loan-config-unconfigured")

    view
    |> form("#on-behalf-form", %{
      on_behalf: %{
        employee_id: employee.id,
        amount: "300000",
        tenor_months: "1",
        start_period: "2027-01",
        reason: "Input HR live"
      }
    })
    |> render_submit()

    assert Enum.any?(Loans.list_for_employee(employee.id), & &1.input_by_hr)

    {:ok, _dash, html} = live(log_in_user(build_conn(), hr), ~p"/hr")
    assert html =~ "Kasbon"
    assert html =~ "Buka panel kasbon"
    # Dashboard hitungan saja: nama karyawan + sisa tidak tampil
    # di panel kasbon dashboard.
    panel =
      html |> String.split("loan-panel") |> List.last() |> String.split("</section>") |> hd()

    refute panel =~ "Karyawan Atas Nama"
    refute panel =~ "900.000"
  end

  test "beranda karyawan menampilkan kasbon aktif + sisa sendiri", %{conn: conn} do
    {user, employee} = employee_with_user!()
    _loan = active_loan_fixture(user, employee)

    conn = log_in_user(conn, user)
    {:ok, _view, html} = live(conn, ~p"/beranda-saya")
    assert html =~ "Kasbon saya"
    assert html =~ "900.000"
    assert html =~ "Klaim &amp; Kasbon Saya" or html =~ "Klaim & Kasbon Saya"
  end
end
