defmodule HrisWeb.PayrollLiveTest do
  use HrisWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures, only: [attendance_days_fixture: 2, hr_user_and_employee: 0]
  import Hris.PayrollFixtures

  alias Hris.Payroll

  setup do
    put_overtime_config(rate_per_hour: 25_000, holiday_multiplier: nil)
    :ok
  end

  defp hr_conn(conn) do
    %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
    salary_config_fixture(hr_employee)
    {log_in_user(conn, hr_user), hr_user}
  end

  describe "akses" do
    test "karyawan dan atasan ditolak dari penggajian HR server-side", %{conn: _conn} do
      for role <- ["karyawan", "atasan"] do
        conn_role = log_in_user(build_conn(), user_with_role_fixture(role))

        for path <- [~p"/hr/penggajian", ~p"/hr/penggajian/konfigurasi-gaji"] do
          assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn_role, path)
          assert flash["error"] =~ "tidak memiliki izin"
        end
      end
    end
  end

  describe "alur HR: konfigurasi, generate, koreksi, terbit" do
    test "HR mengisi konfigurasi gaji lalu generate dan menerbitkan slip", %{conn: conn} do
      {conn, _hr_user} = hr_conn(conn)
      employee = employee_fixture(%{name: "Karyawan Slip"})
      attendance_days_fixture(employee, [~D[2026-11-02], ~D[2026-11-03]])

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/konfigurasi-gaji")
      assert has_element?(view, "#salary-config-form")

      view
      |> element("#select-employee-form")
      |> render_change(%{"employee_id" => to_string(employee.id)})

      assert has_element?(view, "#missing-config-warning")

      view
      |> form("#salary-config-form",
        salary_config: %{
          basic_salary: "4300000",
          allowance: "450000",
          meal_daily_rate: "25000",
          transport_daily_rate: "20000"
        }
      )
      |> render_submit()

      assert has_element?(view, "#config-complete")

      # Sprint 19: profil pajak wajib sebelum generate/publish.
      tax_profile_fixture(employee)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian")
      assert has_element?(view, "#payroll-config-status")
      assert has_element?(view, "#tax-completeness-panel")

      {:error, {:live_redirect, %{to: show_path}}} =
        view
        |> form("#create-run-form", run: %{"year" => "2026", "month" => "11"})
        |> render_submit()

      {:ok, view, _html} = live(conn, show_path)
      view |> element("#generate-payslips") |> render_click()
      assert has_element?(view, "#payslips")
      assert render(view) =~ "Karyawan Slip"

      run = Payroll.list_runs() |> hd()
      slip = Payroll.get_run!(run.id).payslips |> Enum.find(&(&1.employee_id == employee.id))

      # Kartu mobile slip + tombol koreksi suffix -mobile.
      assert has_element?(view, "#payslip-mobile-#{slip.id}")
      assert has_element?(view, "#select-payslip-mobile-#{slip.id}")

      view |> element("#select-payslip-#{slip.id}") |> render_click()
      assert has_element?(view, "#correction-form")

      view
      |> form("#correction-form",
        correction: %{"pph21_amount" => "50000", "reason" => "hitung manual"}
      )
      |> render_submit()

      assert has_element?(view, "#correction-audit")
      assert render(view) =~ "pph21_amount"

      # Sprint 22 maker-checker: ajukan -> pemeriksa lain setujui -> terbitkan.
      view |> element("#submit-run") |> render_click()
      assert Payroll.get_run!(run.id).status == "menunggu_persetujuan"
      assert has_element?(view, "#run-locked-note")

      checker = checker_user_fixture()
      {:ok, _approved} = Payroll.approve_run(Payroll.get_run!(run.id), checker)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run}")
      view |> element("#publish-run") |> render_click()
      assert Payroll.get_run!(run.id).status == "published"
    end

    test "karyawan konfigurasi belum lengkap tampil sebagai peringatan, bukan slip nol", %{
      conn: conn
    } do
      {conn, hr_user} = hr_conn(conn)
      employee_fixture(%{name: "Belum Lengkap"})
      {:ok, run} = Payroll.create_run(2026, 11, hr_user)

      {:ok, view, _html} = live(conn, ~p"/hr/penggajian/#{run}")
      view |> element("#generate-payslips") |> render_click()

      assert has_element?(view, "#missing-config-list")
      assert render(view) =~ "Belum Lengkap"
    end
  end

  describe "slip gaji saya" do
    test "karyawan hanya melihat slip terbit miliknya", %{conn: conn} do
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      salary_config_fixture(hr_employee)

      employee_user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Pemilik Slip", user_id: employee_user.id})
      salary_config_fixture(employee)
      attendance_days_fixture(employee, [~D[2026-11-02]])

      other_user = user_with_role_fixture("karyawan")
      other = employee_fixture(%{name: "Orang Lain", user_id: other_user.id})
      salary_config_fixture(other)
      attendance_days_fixture(other, [~D[2026-11-02]])

      {:ok, run} = Payroll.create_run(2026, 11, hr_user)
      {:ok, _} = Payroll.generate_payslips(run, hr_user)

      # Draf belum terlihat.
      conn_employee = log_in_user(build_conn(), employee_user)
      {:ok, view, _html} = live(conn_employee, ~p"/slip-gaji-saya")
      assert has_element?(view, "#no-payslips")

      {:ok, _} = publish_via_approval!(run, hr_user)

      {:ok, view, html} = live(conn_employee, ~p"/slip-gaji-saya")
      assert has_element?(view, "#payslip-detail")
      assert has_element?(view, "#bpjs-breakdown")
      assert html =~ "Rincian PPh 21"
      assert has_element?(view, "#pph21-detail")
      refute html =~ "Orang Lain"

      conn_other = log_in_user(conn, other_user)
      {:ok, _view, html_other} = live(conn_other, ~p"/slip-gaji-saya")
      refute html_other =~ "Pemilik Slip"
    end
  end
end
