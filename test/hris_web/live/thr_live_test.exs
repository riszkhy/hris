defmodule HrisWeb.ThrLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Hris.DocumentsFixtures, only: [user_with_permissions_fixture: 1]
  import Hris.EmployeesFixtures
  import Hris.PayrollFixtures

  alias Hris.{Payroll, Thr}

  defp employee_with_salary!(attrs) do
    employee = employee_fixture(attrs)
    salary_config_fixture(employee)
    employee
  end

  describe "akses" do
    test "karyawan/atasan ditolak server-side, approve-only tanpa nominal per karyawan", %{
      conn: _conn
    } do
      hr = user_with_role_fixture("hr")
      employee_with_salary!(%{name: "Akses THR", hire_date: ~D[2025-01-01]})

      {:ok, run} =
        Thr.create_run(%{"holiday_key" => "idul_fitri", "holiday_date" => "2027-03-20"}, hr)

      {:ok, _} = Thr.generate_payslips(run, hr)

      for user <- [user_with_role_fixture("karyawan"), user_with_role_fixture("atasan")] do
        conn = log_in_user(build_conn(), user)

        assert {:error, {:redirect, %{to: "/", flash: flash}}} =
                 live(conn, ~p"/hr/penggajian/thr")

        assert flash["error"] =~ "tidak memiliki izin"
      end

      checker = user_with_permissions_fixture(["payroll.approve"])
      conn = log_in_user(build_conn(), checker)
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/thr/#{run.id}")
      assert has_element?(view, "#thr-summary-strip")
      assert has_element?(view, "#thr-detail-hidden")
      refute has_element?(view, "#generate-thr")
      # Snapshot total tampil untuk pemeriksa, rincian dasar upah
      # per karyawan tidak.
      refute render(view) =~ "Dasar upah sebulan"
    end
  end

  describe "UAT-42 layar: buat run, generate, ajukan, setujui, terbitkan, slip karyawan" do
    test "alur lengkap Penggajian → THR + Slip Saya + baris THR slip gaji", %{conn: conn} do
      hr = user_with_role_fixture("hr")
      employee_user = user_with_role_fixture("karyawan")

      delapan =
        employee_with_salary!(%{
          name: "Delapan Bulan Live",
          hire_date: ~D[2026-07-20],
          user_id: employee_user.id
        })

      employee_with_salary!(%{name: "Empat Belas Live", hire_date: ~D[2026-01-20]})
      employee_with_salary!(%{name: "Baru Live", hire_date: ~D[2027-02-28]})

      conn = log_in_user(conn, hr)
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/thr")
      assert has_element?(view, "#create-thr-run-form")

      view
      |> form("#create-thr-run-form", %{
        thr_run: %{
          holiday_key: "idul_fitri",
          holiday_date: "2027-03-20",
          payment_date: "",
          multiplier: "1",
          recipient_mode: "semua"
        }
      })
      |> render_submit()

      run = hd(Thr.list_runs())
      assert run.payment_date == ~D[2027-03-13]
      assert_redirect(view, ~p"/hr/penggajian/thr/#{run.id}")

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/thr/#{run.id}")
      assert has_element?(view, "#thr-summary-strip")
      assert has_element?(view, "#unduh-laporan-thr")

      view |> element("#generate-thr") |> render_click()
      html = render(view)
      assert html =~ "Delapan Bulan Live"
      assert html =~ "Rp 3.166.666"
      assert html =~ "Rp 4.750.000"
      assert has_element?(view, "#thr-not-eligible")
      assert html =~ "Baru Live"
      assert html =~ "belum berhak"

      view |> element("#submit-thr") |> render_click()
      assert render(view) =~ "Menunggu Persetujuan"
      refute has_element?(view, "#generate-thr")

      # Finance (payroll.approve) menyetujui dari layarnya.
      checker = checker_user_fixture()
      conn_checker = log_in_user(build_conn(), checker)
      {:ok, view_checker, _html} = live(conn_checker, ~p"/hr/penggajian/thr/#{run.id}")
      assert has_element?(view_checker, "#thr-comparison")
      assert has_element?(view_checker, "#approve-thr")
      view_checker |> element("#approve-thr") |> render_click()
      assert render(view_checker) =~ "Disetujui"

      # HR menerbitkan (penyetuju tidak menerbitkan).
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/thr/#{run.id}")
      assert has_element?(view, "#publish-thr")
      view |> element("#publish-thr") |> render_click()
      assert render(view) =~ "Terbit"
      assert has_element?(view, "#mark-thr-paid-form")

      # Slip THR karyawan di Slip Saya + catatan pajak.
      conn_employee = log_in_user(build_conn(), employee_user)
      {:ok, view_employee, _html} = live(conn_employee, ~p"/slip-gaji-saya")
      assert has_element?(view_employee, "#thr-payslips")
      html_employee = render(view_employee)
      assert html_employee =~ "Slip THR Idul Fitri 2027"
      assert html_employee =~ "Rp 3.166.666"
      assert html_employee =~ "PPh 21 dipotong bersama gaji bulan Maret 2027"

      # Payroll bulan pembayaran memuat baris THR di slip gaji.
      {:ok, payroll_run} = Payroll.create_run(2027, 3, hr)
      assert {:ok, %{thr_adjustments_created: 2}} = Payroll.generate_payslips(payroll_run, hr)
      assert {:ok, _published_payroll} = publish_via_approval!(payroll_run, hr)

      {:ok, view_employee, _html} = live(conn_employee, ~p"/slip-gaji-saya")
      html_employee = render(view_employee)
      assert html_employee =~ "THR Idul Fitri"
      assert delapan.id
    end

    test "peringatan H-7, pengecualian, koreksi, tambah manual, status bayar di layar", %{
      conn: conn
    } do
      hr = user_with_role_fixture("hr")
      employee = employee_with_salary!(%{name: "Layar Koreksi", hire_date: ~D[2025-01-01]})

      nonaktif =
        employee_with_salary!(%{name: "Layar PHK", hire_date: ~D[2025-06-01], active: false})

      {:ok, run} =
        Thr.create_run(
          %{
            "holiday_key" => "idul_fitri",
            "holiday_date" => "2027-03-20",
            "payment_date" => "2027-03-18"
          },
          hr
        )

      conn = log_in_user(conn, hr)
      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/thr/#{run.id}")
      assert has_element?(view, "#thr-payment-late-warning")

      view |> element("#generate-thr") |> render_click()

      slip = hd(Thr.list_payslips(run))

      view
      |> form("#correct-thr-form-#{slip.id}", %{
        amount: "5000000",
        reason: "kebijakan perusahaan"
      })
      |> render_submit()

      assert render(view) =~ "Rp 5.000.000"
      assert render(view) =~ "kebijakan perusahaan"

      view
      |> form("#add-manual-thr-form", %{
        manual: %{
          employee_id: to_string(nonaktif.id),
          employment_end_date: "2027-03-10",
          reason: "PHK menjelang hari raya",
          basis_note: ""
        }
      })
      |> render_submit()

      assert render(view) =~ "Layar PHK"
      assert render(view) =~ "Tambah manual pasca-PHK"

      view
      |> form("#add-thr-exclusion-form", %{
        employee_id: to_string(employee.id),
        reason: "hari rayanya berbeda"
      })
      |> render_submit()

      assert render(view) =~ "hari rayanya berbeda"
      assert has_element?(view, "#thr-exclusions")
    end
  end
end
